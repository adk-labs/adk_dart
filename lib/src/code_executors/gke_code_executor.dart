/// GKE-backed code execution models and executor implementation.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../agents/invocation_context.dart';
import 'base_code_executor.dart';
import 'code_execution_utils.dart';

/// Outcome statuses returned while watching a GKE job.
enum GkeJobStatus {
  /// Job completed successfully.
  succeeded,

  /// Job terminated with a failure.
  failed,

  /// Job did not finish before the watch timeout elapsed.
  timedOut,
}

/// Result payload returned by [GkeApiClient.watchJob].
class GkeJobWatchResult {
  /// Creates a GKE job watch result.
  GkeJobWatchResult({required this.status, this.logs = '', this.errorMessage});

  /// Final job status.
  final GkeJobStatus status;

  /// Captured logs.
  final String logs;

  /// Optional error message.
  final String? errorMessage;
}

/// API abstraction for interacting with Kubernetes resources.
abstract class GkeApiClient {
  /// Creates a ConfigMap containing source code.
  Future<void> createCodeConfigMap({
    required String namespace,
    required Map<String, Object?> body,
  });

  /// Creates a Job resource and returns its API payload.
  Future<Map<String, Object?>> createJob({
    required String namespace,
    required Map<String, Object?> body,
  });

  /// Patches a ConfigMap resource.
  Future<void> patchConfigMap({
    required String namespace,
    required String name,
    required Map<String, Object?> body,
  });

  /// Watches job status until completion/failure/timeout.
  Future<GkeJobWatchResult> watchJob({
    required String namespace,
    required String jobName,
    required int timeoutSeconds,
  });
}

/// Pure-Dart Kubernetes Batch/v1 REST client implementing [GkeApiClient].
class HttpGkeApiClient implements GkeApiClient {
  /// Creates a Kubernetes REST client targeting [apiServer].
  HttpGkeApiClient({
    required String apiServer,
    this.bearerToken,
    this.bearerTokenProvider,
    http.Client? httpClient,
    this.pollInterval = const Duration(seconds: 2),
  }) : apiServer = apiServer.endsWith('/')
           ? apiServer.substring(0, apiServer.length - 1)
           : apiServer,
       _httpClient = httpClient;

  /// Creates an [HttpGkeApiClient] from in-cluster Kubernetes environment
  /// variables (`KUBERNETES_SERVICE_HOST` and `KUBERNETES_SERVICE_PORT`), or
  /// returns `null` when not running inside a cluster.
  static HttpGkeApiClient? fromEnvironment({
    Map<String, String>? environment,
    String serviceAccountTokenPath =
        '/var/run/secrets/kubernetes.io/serviceaccount/token',
    http.Client? httpClient,
    Duration pollInterval = const Duration(seconds: 2),
  }) {
    final Map<String, String> env = environment ?? Platform.environment;
    final String host = (env['KUBERNETES_SERVICE_HOST'] ?? '').trim();
    final String port = (env['KUBERNETES_SERVICE_PORT'] ?? '').trim();
    if (host.isEmpty || port.isEmpty) {
      return null;
    }
    String? token = env['KUBERNETES_BEARER_TOKEN']?.trim();
    if (token == null || token.isEmpty) {
      final File tokenFile = File(serviceAccountTokenPath);
      if (tokenFile.existsSync()) {
        token = tokenFile.readAsStringSync().trim();
      }
    }
    if (token == null || token.isEmpty) {
      return null;
    }
    final String formattedHost = host.contains(':') ? '[$host]' : host;
    return HttpGkeApiClient(
      apiServer: 'https://$formattedHost:$port',
      bearerToken: token,
      httpClient: httpClient,
      pollInterval: pollInterval,
    );
  }

  /// Kubernetes API server base URL.
  final String apiServer;

  /// Optional static bearer token for Kubernetes API authentication.
  final String? bearerToken;

  /// Optional async bearer token provider.
  final Future<String?> Function()? bearerTokenProvider;

  /// Interval between job status polls in [watchJob].
  final Duration pollInterval;

  final http.Client? _httpClient;

  Future<Map<String, String>> _buildHeaders({
    String contentType = 'application/json',
  }) async {
    String? token = bearerToken?.trim();
    if ((token == null || token.isEmpty) && bearerTokenProvider != null) {
      token = (await bearerTokenProvider!())?.trim();
    }
    return <String, String>{
      'Content-Type': contentType,
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  @override
  Future<void> createCodeConfigMap({
    required String namespace,
    required Map<String, Object?> body,
  }) async {
    final http.Client client = _httpClient ?? http.Client();
    try {
      final Uri uri = Uri.parse(
        '$apiServer/api/v1/namespaces/${Uri.encodeComponent(namespace)}/configmaps',
      );
      final http.Response response = await client.post(
        uri,
        headers: await _buildHeaders(),
        body: jsonEncode(body),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw StateError(
          'Kubernetes createCodeConfigMap failed (${response.statusCode}): '
          '${response.body}',
        );
      }
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  @override
  Future<Map<String, Object?>> createJob({
    required String namespace,
    required Map<String, Object?> body,
  }) async {
    final http.Client client = _httpClient ?? http.Client();
    try {
      final Uri uri = Uri.parse(
        '$apiServer/apis/batch/v1/namespaces/${Uri.encodeComponent(namespace)}/jobs',
      );
      final http.Response response = await client.post(
        uri,
        headers: await _buildHeaders(),
        body: jsonEncode(body),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw StateError(
          'Kubernetes createJob failed (${response.statusCode}): '
          '${response.body}',
        );
      }
      final Object? decoded = jsonDecode(response.body);
      return _asMap(decoded);
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  @override
  Future<void> patchConfigMap({
    required String namespace,
    required String name,
    required Map<String, Object?> body,
  }) async {
    final http.Client client = _httpClient ?? http.Client();
    try {
      final Uri uri = Uri.parse(
        '$apiServer/api/v1/namespaces/${Uri.encodeComponent(namespace)}'
        '/configmaps/${Uri.encodeComponent(name)}',
      );
      final http.Response response = await client.patch(
        uri,
        headers: await _buildHeaders(
          contentType: 'application/strategic-merge-patch+json',
        ),
        body: jsonEncode(body),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw StateError(
          'Kubernetes patchConfigMap failed (${response.statusCode}): '
          '${response.body}',
        );
      }
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  @override
  Future<GkeJobWatchResult> watchJob({
    required String namespace,
    required String jobName,
    required int timeoutSeconds,
  }) async {
    final http.Client client = _httpClient ?? http.Client();
    final DateTime deadline = DateTime.now().add(
      Duration(seconds: timeoutSeconds),
    );
    try {
      while (true) {
        final Uri jobUri = Uri.parse(
          '$apiServer/apis/batch/v1/namespaces/${Uri.encodeComponent(namespace)}'
          '/jobs/${Uri.encodeComponent(jobName)}',
        );
        final http.Response jobResp = await client.get(
          jobUri,
          headers: await _buildHeaders(),
        );
        if (jobResp.statusCode < 200 || jobResp.statusCode >= 300) {
          throw StateError(
            'Kubernetes watchJob failed (${jobResp.statusCode}): '
            '${jobResp.body}',
          );
        }
        final Map<String, Object?> jobJson = _asMap(jsonDecode(jobResp.body));
        final Map<String, Object?> status = _asMap(jobJson['status']);
        final int succeeded = (status['succeeded'] as num?)?.toInt() ?? 0;
        final int failed = (status['failed'] as num?)?.toInt() ?? 0;
        if (succeeded >= 1) {
          final String logs = await _fetchJobPodLogs(
            client: client,
            namespace: namespace,
            jobName: jobName,
          );
          return GkeJobWatchResult(
            status: GkeJobStatus.succeeded,
            logs: logs,
          );
        }
        if (failed >= 1) {
          final String logs = await _fetchJobPodLogs(
            client: client,
            namespace: namespace,
            jobName: jobName,
          );
          return GkeJobWatchResult(
            status: GkeJobStatus.failed,
            logs: logs,
            errorMessage: 'GKE Job $jobName failed.',
          );
        }
        if (!DateTime.now().isBefore(deadline)) {
          return GkeJobWatchResult(
            status: GkeJobStatus.timedOut,
            errorMessage: 'Timed out waiting for GKE Job $jobName.',
          );
        }
        await Future<void>.delayed(pollInterval);
      }
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  Future<String> _fetchJobPodLogs({
    required http.Client client,
    required String namespace,
    required String jobName,
  }) async {
    final Uri podsUri = Uri.parse(
      '$apiServer/api/v1/namespaces/${Uri.encodeComponent(namespace)}/pods',
    ).replace(
      queryParameters: <String, String>{'labelSelector': 'job-name=$jobName'},
    );
    final http.Response podsResp = await client.get(
      podsUri,
      headers: await _buildHeaders(),
    );
    if (podsResp.statusCode < 200 || podsResp.statusCode >= 300) {
      return '';
    }
    final Map<String, Object?> podsJson = _asMap(jsonDecode(podsResp.body));
    final Object? rawItems = podsJson['items'];
    if (rawItems is! List || rawItems.isEmpty) {
      return '';
    }
    final Map<String, Object?> firstPod = _asMap(rawItems.first);
    final Map<String, Object?> metadata = _asMap(firstPod['metadata']);
    final String podName = _asString(metadata['name']);
    if (podName.isEmpty) {
      return '';
    }
    final Uri logUri = Uri.parse(
      '$apiServer/api/v1/namespaces/${Uri.encodeComponent(namespace)}'
      '/pods/${Uri.encodeComponent(podName)}/log',
    );
    final http.Response logResp = await client.get(
      logUri,
      headers: await _buildHeaders(),
    );
    if (logResp.statusCode < 200 || logResp.statusCode >= 300) {
      return '';
    }
    return logResp.body;
  }
}

/// Code executor that submits jobs to GKE or falls back locally.
class GkeCodeExecutor extends BaseCodeExecutor {
  /// Creates a GKE code executor.
  GkeCodeExecutor({
    this.namespace = 'default',
    this.image = 'python:3.11-slim',
    int timeoutSeconds = 300,
    this.cpuRequested = '200m',
    this.memRequested = '256Mi',
    this.cpuLimit = '500m',
    this.memLimit = '512Mi',
    this.kubeconfigPath,
    this.kubeconfigContext,
    this.executorType = 'job',
    this.sandboxGatewayName,
    @Deprecated('Use sandboxWarmpool instead.')
    this.sandboxTemplate = 'python-sandbox-template',
    this.sandboxWarmpool,
    this.sandboxConnectionConfig,
    GkeApiClient? apiClient,
  }) : _apiClient = apiClient,
       super(timeoutSeconds: timeoutSeconds) {
    if (executorType == 'sandbox') {
      if (sandboxConnectionConfig != null &&
          sandboxGatewayName != null &&
          sandboxGatewayName!.isNotEmpty) {
        throw ArgumentError(
          'Cannot set both `sandboxConnectionConfig` and `sandboxGatewayName`.',
        );
      }
      resolveSandboxWarmpool();
    }
  }

  /// Execution mode (`'job'` or `'sandbox'`).
  final String executorType;

  /// Kubernetes Gateway name used to reach the Agent Sandbox router.
  final String? sandboxGatewayName;

  /// Deprecated alias for [sandboxWarmpool].
  @Deprecated('Use sandboxWarmpool instead.')
  final String? sandboxTemplate;

  /// Name of the `SandboxWarmPool` to claim sandboxes from in sandbox mode.
  final String? sandboxWarmpool;

  /// Optional connection configuration passed to `SandboxClient`.
  final Object? sandboxConnectionConfig;

  /// Resolves the warm pool name to claim sandboxes from in sandbox mode.
  String resolveSandboxWarmpool() {
    // ignore: deprecated_member_use_from_same_package
    final String? warmpool = sandboxWarmpool ?? sandboxTemplate;
    if (warmpool == null || warmpool.trim().isEmpty) {
      throw ArgumentError(
        'A non-empty `sandboxWarmpool` (or deprecated `sandboxTemplate`) is '
        "required when `executorType == 'sandbox'`.",
      );
    }
    return warmpool;
  }

  /// Kubernetes namespace where jobs are created.
  final String namespace;

  /// Container image used for execution jobs.
  final String image;

  /// Timeout in seconds applied to job execution.
  @override
  int get timeoutSeconds => super.timeoutSeconds ?? 300;

  /// Requested CPU resources for the job container.
  final String cpuRequested;

  /// Requested memory resources for the job container.
  final String memRequested;

  /// CPU limit for the job container.
  final String cpuLimit;

  /// Memory limit for the job container.
  final String memLimit;

  /// Optional kubeconfig path used by external clients.
  final String? kubeconfigPath;

  /// Optional kubeconfig context used by external clients.
  final String? kubeconfigContext;
  final GkeApiClient? _apiClient;

  /// Builds a Kubernetes Job manifest for code execution.
  Map<String, Object?> createJobManifest({
    required String jobName,
    required String configMapName,
    required InvocationContext invocationContext,
    String? executeType,
  }) {
    final String? normalizedExecuteType = executeType?.trim();
    return <String, Object?>{
      'apiVersion': 'batch/v1',
      'kind': 'Job',
      'metadata': <String, Object?>{
        'name': jobName,
        'annotations': <String, Object?>{
          'adk.agent.google.com/invocation-id': invocationContext.invocationId,
          if (normalizedExecuteType != null && normalizedExecuteType.isNotEmpty)
            'adk.agent.google.com/execute-type': normalizedExecuteType,
        },
      },
      'spec': <String, Object?>{
        'backoffLimit': 0,
        'ttlSecondsAfterFinished': 600,
        'template': <String, Object?>{
          'spec': <String, Object?>{
            'restartPolicy': 'Never',
            'runtimeClassName': 'gvisor',
            'tolerations': <Map<String, Object?>>[
              <String, Object?>{
                'key': 'sandbox.gke.io/runtime',
                'operator': 'Equal',
                'value': 'gvisor',
                'effect': 'NoSchedule',
              },
            ],
            'volumes': <Map<String, Object?>>[
              <String, Object?>{
                'name': 'code-volume',
                'configMap': <String, Object?>{'name': configMapName},
              },
            ],
            'containers': <Map<String, Object?>>[
              <String, Object?>{
                'name': 'code-runner',
                'image': image,
                'command': <String>['python3', '/app/code.py'],
                'volumeMounts': <Map<String, Object?>>[
                  <String, Object?>{'name': 'code-volume', 'mountPath': '/app'},
                ],
                'securityContext': <String, Object?>{
                  'runAsNonRoot': true,
                  'runAsUser': 1001,
                  'allowPrivilegeEscalation': false,
                  'readOnlyRootFilesystem': true,
                  'capabilities': <String, Object?>{
                    'drop': <String>['ALL'],
                  },
                },
                'resources': <String, Object?>{
                  'requests': <String, String>{
                    'cpu': cpuRequested,
                    'memory': memRequested,
                  },
                  'limits': <String, String>{
                    'cpu': cpuLimit,
                    'memory': memLimit,
                  },
                },
              },
            ],
          },
        },
      },
    };
  }

  /// Executes a raw command using local Python fallback.
  @override
  Future<CodeExecutionResult> execute(CodeExecutionRequest request) async {
    final ProcessResult result = await Process.run(
      _pythonBinary(),
      <String>['-c', request.command],
      workingDirectory: request.workingDirectory,
      environment: request.environment,
    ).timeout(Duration(seconds: timeoutSeconds));

    final String note =
        '[GKE executor local fallback] Job manifest submission is not available in this runtime.\n';
    if (result.exitCode == 0) {
      return CodeExecutionResult(
        exitCode: result.exitCode,
        stdout: '$note${result.stdout}',
      );
    }
    return CodeExecutionResult(
      exitCode: result.exitCode,
      stderr: '$note${result.stderr}',
    );
  }

  /// Executes code through the configured GKE client or local fallback.
  @override
  Future<CodeExecutionResult> executeCode(
    InvocationContext invocationContext,
    CodeExecutionInput codeExecutionInput,
  ) async {
    final GkeApiClient? apiClient = _apiClient;
    if (apiClient != null) {
      final String randomSuffix = _randomSuffix(10);
      final String jobName = 'adk-exec-$randomSuffix';
      final String configMapName = 'code-src-$jobName';

      try {
        await apiClient.createCodeConfigMap(
          namespace: namespace,
          body: createCodeConfigMapBody(configMapName, codeExecutionInput.code),
        );

        final Map<String, Object?> createdJob = await apiClient.createJob(
          namespace: namespace,
          body: createJobManifest(
            jobName: jobName,
            configMapName: configMapName,
            invocationContext: invocationContext,
            executeType: codeExecutionInput.executeType,
          ),
        );

        final String ownerApiVersion =
            _asString(createdJob['apiVersion']).isEmpty
            ? 'batch/v1'
            : _asString(createdJob['apiVersion']);
        final String ownerKind = _asString(createdJob['kind']).isEmpty
            ? 'Job'
            : _asString(createdJob['kind']);
        final Map<String, Object?> metadata = _asMap(createdJob['metadata']);
        final String ownerName = _asString(metadata['name']).isEmpty
            ? jobName
            : _asString(metadata['name']);
        final String ownerUid = _asString(metadata['uid']);

        if (ownerUid.isNotEmpty) {
          // Matching Python behavior: owner-reference patch is best-effort and
          // must not fail the whole execution path.
          try {
            await apiClient.patchConfigMap(
              namespace: namespace,
              name: configMapName,
              body: addOwnerReferencePatch(
                ownerApiVersion: ownerApiVersion,
                ownerKind: ownerKind,
                ownerName: ownerName,
                ownerUid: ownerUid,
              ),
            );
          } catch (_) {
            // Ignore patch errors and continue with job watch.
          }
        }

        final GkeJobWatchResult watch = await apiClient.watchJob(
          namespace: namespace,
          jobName: jobName,
          timeoutSeconds: timeoutSeconds,
        );

        if (watch.status == GkeJobStatus.succeeded) {
          return CodeExecutionResult(stdout: watch.logs);
        }
        if (watch.status == GkeJobStatus.failed) {
          return CodeExecutionResult(
            stderr: 'Job failed. Logs:\n${watch.logs}',
          );
        }
        return CodeExecutionResult(
          stderr:
              watch.errorMessage ??
              'Executor timed out after ${timeoutSeconds}s.',
          timedOut: true,
          exitCode: -1,
        );
      } on TimeoutException catch (error) {
        return CodeExecutionResult(
          stderr: 'Executor timed out: $error',
          timedOut: true,
          exitCode: -1,
        );
      } catch (error) {
        return CodeExecutionResult(
          stderr: 'Kubernetes API error: $error',
          exitCode: -1,
        );
      }
    }

    final Directory tempDir = await Directory.systemTemp.createTemp(
      'adk_gke_exec_',
    );
    try {
      for (final CodeExecutionFile file in codeExecutionInput.inputFiles) {
        final File out = File('${tempDir.path}/${file.name}');
        await out.parent.create(recursive: true);
        await out.writeAsBytes(_toBytes(file.content));
      }

      return await execute(
        CodeExecutionRequest(
          command: codeExecutionInput.code,
          workingDirectory: tempDir.path,
        ),
      );
    } on TimeoutException {
      return CodeExecutionResult(
        exitCode: -1,
        timedOut: true,
        stderr: 'Executor timed out after ${timeoutSeconds}s.',
      );
    } finally {
      await tempDir.delete(recursive: true);
    }
  }

  /// Builds a ConfigMap payload containing [code] under `code.py`.
  Map<String, Object?> createCodeConfigMapBody(String name, String code) {
    return <String, Object?>{
      'metadata': <String, Object?>{'name': name},
      'data': <String, String>{'code.py': code},
    };
  }

  /// Builds a patch payload that adds an owner reference to a ConfigMap.
  Map<String, Object?> addOwnerReferencePatch({
    required String ownerApiVersion,
    required String ownerKind,
    required String ownerName,
    required String ownerUid,
  }) {
    return <String, Object?>{
      'metadata': <String, Object?>{
        'ownerReferences': <Map<String, Object?>>[
          <String, Object?>{
            'apiVersion': ownerApiVersion,
            'kind': ownerKind,
            'name': ownerName,
            'uid': ownerUid,
            'controller': true,
          },
        ],
      },
    };
  }

  String _pythonBinary() {
    for (final String candidate in <String>['python3', 'python']) {
      try {
        final ProcessResult probe = Process.runSync(candidate, <String>[
          '--version',
        ]);
        if (probe.exitCode == 0) {
          return candidate;
        }
      } catch (_) {
        // Try next candidate.
      }
    }
    return 'python3';
  }
}

String _randomSuffix(int length) {
  const String alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
  final Random random = Random();
  return List<String>.generate(
    length,
    (_) => alphabet[random.nextInt(alphabet.length)],
  ).join();
}

String _asString(Object? value) {
  if (value == null) {
    return '';
  }
  return '$value';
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
