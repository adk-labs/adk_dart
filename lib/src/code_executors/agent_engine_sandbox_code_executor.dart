/// Agent Engine sandbox-backed code execution implementation.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../agents/invocation_context.dart';
import '../tools/_google_access_token.dart';
import '../utils/vertex_ai_lro_utils.dart';
import 'base_code_executor.dart';
import 'code_execution_utils.dart';

const int _maxRememberedSessions = 1024;
final RegExp _agentEngineResourceNamePattern = RegExp(
  r'^projects/([a-zA-Z0-9_-]+)/locations/([a-zA-Z0-9_-]+)/reasoningEngines/(\d+)$',
);
final RegExp _sandboxResourceNamePattern = RegExp(
  r'^projects/([a-zA-Z0-9_-]+)/locations/([a-zA-Z0-9_-]+)/reasoningEngines/(\d+)/sandboxEnvironments/(\d+)$',
);
final RegExp _digitsOnlyPattern = RegExp(r'^\d+$');

bool _belongsToAgentEngine(
  String sandboxName,
  String? agentEngineResourceName,
) {
  if (agentEngineResourceName == null || agentEngineResourceName.isEmpty) {
    return false;
  }
  final RegExpMatch? engineMatch = _agentEngineResourceNamePattern.firstMatch(
    agentEngineResourceName,
  );
  final RegExpMatch? sandboxMatch = _sandboxResourceNamePattern.firstMatch(
    sandboxName,
  );
  if (engineMatch == null || sandboxMatch == null) {
    return false;
  }
  return sandboxMatch.group(1) == engineMatch.group(1) &&
      sandboxMatch.group(2) == engineMatch.group(2) &&
      sandboxMatch.group(3) == engineMatch.group(3);
}

String _bindSandboxToAgentEngine(
  String sandboxName,
  String? agentEngineResourceName,
) {
  if (agentEngineResourceName == null || agentEngineResourceName.isEmpty) {
    return sandboxName;
  }
  final RegExpMatch? engineMatch = _agentEngineResourceNamePattern.firstMatch(
    agentEngineResourceName,
  );
  final RegExpMatch? sandboxMatch = _sandboxResourceNamePattern.firstMatch(
    sandboxName,
  );
  if (engineMatch == null || sandboxMatch == null) {
    return sandboxName;
  }
  final String engineProject = engineMatch.group(1)!;
  final String sandboxProject = sandboxMatch.group(1)!;
  if (sandboxMatch.group(2) == engineMatch.group(2) &&
      sandboxMatch.group(3) == engineMatch.group(3) &&
      sandboxProject != engineProject &&
      !_digitsOnlyPattern.hasMatch(engineProject) &&
      _digitsOnlyPattern.hasMatch(sandboxProject)) {
    return '$agentEngineResourceName/sandboxEnvironments/'
        '${sandboxMatch.group(4)!}';
  }
  return sandboxName;
}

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

/// Pure-Dart Vertex AI `v1beta1` REST implementation of
/// [AgentEngineSandboxLifecycleClient].
class HttpAgentEngineSandboxClient implements AgentEngineSandboxLifecycleClient {
  /// Creates an HTTP Agent Engine sandbox client.
  HttpAgentEngineSandboxClient({
    this.accessToken,
    this.tokenProvider,
    http.Client? httpClient,
    this.apiEndpoint,
    this.lroPollInterval = const Duration(milliseconds: 500),
    this.lroTimeout = const Duration(seconds: 120),
  }) : _httpClient = httpClient ?? http.Client(),
       _ownsHttpClient = httpClient == null;

  /// Optional static OAuth2 access token override.
  final String? accessToken;

  /// Optional async token provider override.
  final Future<String> Function()? tokenProvider;

  final http.Client _httpClient;
  final bool _ownsHttpClient;

  /// Optional Vertex AI endpoint host or URL override.
  final String? apiEndpoint;

  /// Interval between long-running operation (LRO) status polls.
  final Duration lroPollInterval;

  /// Maximum duration to wait for an LRO to finish.
  final Duration lroTimeout;

  /// Releases the underlying HTTP client when created internally by this
  /// client.
  void close() {
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }

  Uri _v1beta1Uri(String resourcePath, {String? suffix}) =>
      buildVertexV1Beta1Uri(
        resourcePath,
        suffix: suffix,
        apiEndpoint: apiEndpoint,
      );

  Future<String> _resolveToken() async {
    final String? direct = accessToken?.trim();
    if (direct != null && direct.isNotEmpty) {
      return direct;
    }
    if (tokenProvider != null) {
      final String provided = (await tokenProvider!()).trim();
      if (provided.isNotEmpty) {
        return provided;
      }
    }
    return resolveDefaultGoogleAccessToken(
      scopes: const <String>['https://www.googleapis.com/auth/cloud-platform'],
    );
  }

  Future<Map<String, Object?>> _requestJson(
    String method,
    Uri uri, {
    Map<String, Object?>? body,
    String? notFoundResourceName,
  }) async {
    final String token = await _resolveToken();
    final http.Request request = http.Request(method.toUpperCase(), uri);
    request.headers['Authorization'] = 'Bearer $token';
    request.headers['Accept'] = 'application/json';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }

    final http.StreamedResponse streamed = await _httpClient.send(request);
    final String text = await utf8.decodeStream(streamed.stream);
    if (streamed.statusCode == 404 && notFoundResourceName != null) {
      throw AgentEngineSandboxNotFoundException(notFoundResourceName);
    }
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      throw StateError(
        'Vertex AI Agent Engine Sandbox API error (${streamed.statusCode}): $text',
      );
    }
    if (text.trim().isEmpty) {
      return <String, Object?>{};
    }
    final Object? decoded = jsonDecode(text);
    if (decoded is Map) {
      return _asMap(decoded);
    }
    return <String, Object?>{};
  }

  Future<Map<String, Object?>> _pollLro(Map<String, Object?> op) {
    return pollVertexLro(
      initialOperation: op,
      getOperation: (Uri uri) => _requestJson('GET', uri),
      pollInterval: lroPollInterval,
      timeout: lroTimeout,
      apiEndpoint: apiEndpoint,
    );
  }

  @override
  Future<String> createAgentEngine({
    required String projectId,
    required String location,
  }) async {
    final Map<String, Object?> initialOp = await _requestJson(
      'POST',
      _v1beta1Uri('projects/$projectId/locations/$location/reasoningEngines'),
      body: <String, Object?>{},
    );
    final Map<String, Object?> op = await _pollLro(initialOp);
    final Object? response = op['response'];
    if (response is Map && response['name'] is String) {
      return response['name'] as String;
    }
    if (op['name'] is String &&
        !(op['name'] as String).contains('/operations/')) {
      return op['name'] as String;
    }
    throw StateError(
      'Vertex AI createAgentEngine response missing resource name.',
    );
  }

  @override
  Future<String> createSandbox({
    required String agentEngineResourceName,
  }) async {
    final Map<String, Object?> initialOp = await _requestJson(
      'POST',
      _v1beta1Uri(agentEngineResourceName, suffix: '/sandboxEnvironments'),
      body: <String, Object?>{
        'spec': <String, Object?>{
          'codeExecutionEnvironment': <String, Object?>{
            'codeLanguage': 'LANGUAGE_PYTHON',
            'machineConfig': 'MACHINE_CONFIG_VCPU4_RAM4GIB',
          },
        },
      },
    );
    final Map<String, Object?> op = await _pollLro(initialOp);
    final Object? response = op['response'];
    if (response is Map && response['name'] is String) {
      return response['name'] as String;
    }
    if (op['name'] is String &&
        !(op['name'] as String).contains('/operations/')) {
      return op['name'] as String;
    }
    throw StateError(
      'Vertex AI createSandbox response missing sandbox resource name.',
    );
  }

  @override
  Future<String?> getSandboxState({
    required String sandboxResourceName,
  }) async {
    final Map<String, Object?> payload = await _requestJson(
      'GET',
      _v1beta1Uri(sandboxResourceName),
      notFoundResourceName: sandboxResourceName,
    );
    return payload['state'] as String?;
  }

  @override
  Future<AgentEngineSandboxExecutionResponse> executeCode({
    required String sandboxResourceName,
    required Map<String, Object?> inputData,
  }) async {
    final Map<String, Object?> payload = await _requestJson(
      'POST',
      _v1beta1Uri(sandboxResourceName, suffix: ':executeCode'),
      body: <String, Object?>{
        'inputs': <Map<String, Object?>>[
          <String, Object?>{
            'mimeType': 'application/json',
            'data': base64Encode(utf8.encode(jsonEncode(inputData))),
          },
        ],
      },
    );

    final List<AgentEngineSandboxOutput> outputs = <AgentEngineSandboxOutput>[];
    final Object? rawOutputs = payload['outputs'];
    if (rawOutputs is List) {
      for (final Object? item in rawOutputs) {
        if (item is! Map) {
          continue;
        }
        final Map<String, Object?> map = _asMap(item);
        final String? mimeType =
            (map['mimeType'] ?? map['mime_type']) as String?;
        final Object? rawData = map['data'];
        final Object decodedData;
        if (rawData is String) {
          decodedData = _toBytes(rawData);
        } else if (rawData is List<int>) {
          decodedData = rawData;
        } else {
          decodedData = utf8.encode('${rawData ?? ''}');
        }
        final Object? rawMetadata = map['metadata'];
        final Map<String, Object?>? metadata = rawMetadata is Map
            ? _asMap(rawMetadata)
            : null;
        outputs.add(
          AgentEngineSandboxOutput(
            mimeType: mimeType,
            data: decodedData,
            metadata: metadata,
          ),
        );
      }
    }

    return AgentEngineSandboxExecutionResponse(outputs: outputs);
  }
}

/// Code executor backed by Agent Engine sandbox APIs.
class AgentEngineSandboxCodeExecutor extends BaseCodeExecutor {
  /// Creates an Agent Engine sandbox code executor.
  AgentEngineSandboxCodeExecutor({
    this.sandboxResourceName,
    String? agentEngineResourceName,
    AgentEngineSandboxClient? sandboxClient,
    http.Client? httpClient,
    String? accessToken,
    String? apiEndpoint,
    Future<String> Function()? tokenProvider,
    Map<String, String>? environment,
    super.optimizeDataFile = false,
    super.stateful = false,
    super.errorRetryAttempts = 2,
    super.codeBlockDelimiters,
    super.executionResultDelimiters,
    super.timeoutSeconds,
  }) : _sandboxClient =
           sandboxClient ??
           _resolveDefaultSandboxClient(
             httpClient: httpClient,
             accessToken: accessToken,
             apiEndpoint: apiEndpoint,
             tokenProvider: tokenProvider,
             environment: environment,
           ) {
    if (sandboxResourceName != null) {
      final (
        String projectId,
        String location,
      ) = _getProjectIdAndLocationFromResourceName(
        sandboxResourceName!,
        _sandboxResourceNamePattern,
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
      _agentEngineResourceNamePattern,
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
  LinkedHashMap<(String, String, String), String> _sandboxesBySession =
      LinkedHashMap<(String, String, String), String>();
  Map<(String, String, String), Future<void>> _sessionLocks =
      <(String, String, String), Future<void>>{};

  /// Internal lock object used to serialize Agent Engine creation.
  Object get agentEngineCreationLock => _agentEngineCreationLock;

  /// Creates a deep copy of this executor with a fresh creation lock and empty
  /// per-session sandbox bindings.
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
    copy._sandboxesBySession =
        LinkedHashMap<(String, String, String), String>();
    copy._sessionLocks = <(String, String, String), Future<void>>{};
    return copy;
  }

  /// Serializes executor state while excluding locks and session bindings.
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

  /// Restores executor state and reinitializes locks and session bindings.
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
    _sandboxesBySession = LinkedHashMap<(String, String, String), String>();
    _sessionLocks = <(String, String, String), Future<void>>{};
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

  Future<T> _withSessionSandboxLock<T>(
    (String, String, String) sessionKey,
    Future<T> Function() action,
  ) {
    final Completer<void> next = Completer<void>();
    final Future<void> prev = _sessionLocks[sessionKey] ?? Future<void>.value();
    final Future<void> tail = next.future;
    _sessionLocks[sessionKey] = tail;
    return prev.then((_) => action()).whenComplete(() {
      if (identical(_sessionLocks[sessionKey], tail)) {
        _sessionLocks.remove(sessionKey);
      }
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

    final (String, String, String) sessionKey = (
      invocationContext.session.appName,
      invocationContext.session.userId,
      invocationContext.session.id,
    );
    return _withSessionSandboxLock(sessionKey, () async {
      String? sandboxName = _sandboxesBySession[sessionKey];
      if (sandboxName != null) {
        if (_belongsToAgentEngine(sandboxName, agentEngineResourceName)) {
          _sandboxesBySession.remove(sessionKey);
          _sandboxesBySession[sessionKey] = sandboxName;
        } else {
          _sandboxesBySession.remove(sessionKey);
          sandboxName = null;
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
        final String createdName = await client.createSandbox(
          agentEngineResourceName: engineName,
        );
        sandboxName = _bindSandboxToAgentEngine(
          createdName,
          agentEngineResourceName,
        );
        if (_belongsToAgentEngine(sandboxName, agentEngineResourceName)) {
          _sandboxesBySession.remove(sessionKey);
          _sandboxesBySession[sessionKey] = sandboxName;
          while (_sandboxesBySession.length > _maxRememberedSessions) {
            _sandboxesBySession.remove(_sandboxesBySession.keys.first);
          }
        }
      }

      return sandboxName!;
    });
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
    Pattern pattern,
  ) {
    final RegExp regExp = pattern is RegExp ? pattern : RegExp('$pattern');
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

AgentEngineSandboxClient? _resolveDefaultSandboxClient({
  http.Client? httpClient,
  String? accessToken,
  String? apiEndpoint,
  Future<String> Function()? tokenProvider,
  Map<String, String>? environment,
}) {
  final Map<String, String> env = environment ?? Platform.environment;
  final bool hasExplicitAuth =
      httpClient != null ||
      (accessToken != null && accessToken.trim().isNotEmpty) ||
      tokenProvider != null ||
      (env['GOOGLE_OAUTH_ACCESS_TOKEN']?.trim().isNotEmpty ?? false) ||
      (env['GOOGLE_ACCESS_TOKEN']?.trim().isNotEmpty ?? false) ||
      (env['ACCESS_TOKEN']?.trim().isNotEmpty ?? false) ||
      (env['GOOGLE_APPLICATION_CREDENTIALS']?.trim().isNotEmpty ?? false);
  if (!hasExplicitAuth) {
    return null;
  }
  return HttpAgentEngineSandboxClient(
    accessToken: accessToken,
    tokenProvider: tokenProvider,
    httpClient: httpClient,
    apiEndpoint: apiEndpoint,
  );
}
