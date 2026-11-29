/// GKE-backed code execution models and executor implementation.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';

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
    GkeApiClient? apiClient,
  }) : _apiClient = apiClient,
       super(timeoutSeconds: timeoutSeconds);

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
