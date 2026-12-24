/// Deployment command parsing and execution for `adk deploy`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';

import '../version.dart';
import 'deployers/_cloud_run_deployer.dart';
import 'deployers/_docker_deployer.dart';
import 'deployers/_dockerfile_template.dart';
import 'http_agent_engine_runtimes_client.dart';

/// Resolved deployment configuration used to build `gcloud` or `docker` commands.
///
/// ```dart
/// final command = DeployCommand(
///   service: 'my-agent-service',
///   project: 'my-gcp-project',
///   region: 'us-central1',
///   image: 'gcr.io/my-gcp-project/my-agent-service:latest',
/// );
/// final args = toCloudRun(command);
/// ```
class DeployCommand {
  /// Creates a deployment command payload.
  DeployCommand({
    required this.service,
    required this.project,
    required this.region,
    required this.image,
    this.serviceAccount,
    this.agentFolder,
    this.appName,
    this.tempFolder,
    this.port = 8000,
    this.traceToCloud = false,
    this.otelToCloud = false,
    this.withUi = false,
    this.adkVersion,
    this.pythonVersion,
    this.logLevel = 'INFO',
    this.allowOrigins = const <String>[],
    this.sessionServiceUri,
    this.artifactServiceUri,
    this.memoryServiceUri,
    this.useLocalStorage = false,
    this.a2a = false,
    this.triggerSources,
    this.triggerOidcAudience,
    this.triggerOidcServiceAccounts,
    this.withCloudRunSandbox = false,
    this.extraPackages = const <String>[],
    this.providerArgs = const <String>[],
    this.envVars = const <String>[],
    this.apiKey,
    this.agentEngineId,
    this.updateIfExists = false,
    this.displayName = '',
    this.description = '',
    this.agentEngineConfigFile = '',
    this.workerPool,
    this.clusterName,
    this.serviceType = 'ClusterIP',
    this.validateAgentImport = true,
    this.extraArgs = const <String>[],
  });

  /// The service or cluster name to deploy.
  final String service;

  /// The Google Cloud project identifier.
  final String project;

  /// The deployment region.
  final String region;

  /// The container image reference.
  final String image;

  /// Optional Google Cloud service account email used as the runtime identity.
  final String? serviceAccount;

  /// Optional path to the agent source folder.
  final String? agentFolder;

  /// Optional app name of the ADK API server.
  final String? appName;

  /// Optional temp folder for generated deployment source files.
  final String? tempFolder;

  /// Port of the ADK API server.
  final int port;

  /// Whether to enable Cloud Trace.
  final bool traceToCloud;

  /// Whether to enable OpenTelemetry export to GCP.
  final bool otelToCloud;

  /// Whether to deploy the ADK Web UI alongside the API server.
  final bool withUi;

  /// Optional ADK version used in deployment.
  final String? adkVersion;

  /// Optional Python version used in container base image.
  final String? pythonVersion;

  /// Logging level (`DEBUG`, `INFO`, `WARNING`, `ERROR`, `CRITICAL`).
  final String logLevel;

  /// Allowed CORS origins.
  final List<String> allowOrigins;

  /// Optional session service URI.
  final String? sessionServiceUri;

  /// Optional artifact service URI.
  final String? artifactServiceUri;

  /// Optional memory service URI.
  final String? memoryServiceUri;

  /// Whether local `.adk` storage is enabled.
  final bool useLocalStorage;

  /// Whether A2A protocol endpoint is enabled.
  final bool a2a;

  /// Comma-separated list of trigger sources (`pubsub`, `eventarc`).
  final String? triggerSources;

  /// Expected audience for Google-signed OIDC bearer tokens on `/trigger/*`.
  final String? triggerOidcAudience;

  /// Comma-separated list of allowed service account emails on `/trigger/*`.
  final String? triggerOidcServiceAccounts;

  /// Whether to enable the Cloud Run sandbox for code execution.
  final bool withCloudRunSandbox;

  /// Additional local package paths staged into `/app/<basename>`.
  final List<String> extraPackages;

  /// Provider-specific `KEY=VALUE` arguments (`-a` / `--provider-args`).
  final List<String> providerArgs;

  /// Environment variables (`-e` / `--env`) set on the deployed service.
  final List<String> envVars;

  /// Optional Express Mode API key for Agent Engine deployments.
  final String? apiKey;

  /// Optional Agent Engine instance ID to update.
  final String? agentEngineId;

  /// Whether to update a single matching Agent Engine runtime in place when
  /// [agentEngineId] is not provided.
  final bool updateIfExists;

  /// Display name of the agent in Agent Engine.
  final String displayName;

  /// Description of the agent in Agent Engine.
  final String description;

  /// Optional `.agent_engine_config.json` path.
  final String agentEngineConfigFile;

  /// Optional Cloud Build private worker pool resource name.
  final String? workerPool;

  /// Optional GKE cluster name.
  final String? clusterName;

  /// Kubernetes Service type for GKE deployments (`ClusterIP` or `LoadBalancer`).
  final String serviceType;

  /// Whether container startup validates importing the agent before binding `PORT`.
  final bool validateAgentImport;

  /// Additional raw arguments forwarded to `gcloud`.
  final List<String> extraArgs;
}

/// Deploy targets supported by the CLI.
enum DeployTarget {
  /// Google Cloud Run serverless container deployment target.
  cloudRun,

  /// Local Docker container deployment target.
  docker,

  /// Vertex AI Agent Engine reasoning engine deployment target.
  agentEngine,

  /// Google Kubernetes Engine cluster deployment target.
  gke,
}

/// Parsed options for a single `adk deploy` invocation.
class DeployCliOptions {
  /// Creates parsed deploy CLI options.
  DeployCliOptions({
    required this.target,
    required this.service,
    required this.project,
    required this.region,
    required this.image,
    this.serviceAccount,
    this.agentFolder,
    this.appName,
    this.tempFolder,
    this.port = 8000,
    this.traceToCloud = false,
    this.otelToCloud = false,
    this.withUi = false,
    this.adkVersion,
    this.pythonVersion,
    this.logLevel = 'INFO',
    this.allowOrigins = const <String>[],
    this.sessionServiceUri,
    this.artifactServiceUri,
    this.memoryServiceUri,
    this.useLocalStorage = false,
    this.a2a = false,
    this.triggerSources,
    this.triggerOidcAudience,
    this.triggerOidcServiceAccounts,
    this.withCloudRunSandbox = false,
    this.extraPackages = const <String>[],
    this.providerArgs = const <String>[],
    this.envVars = const <String>[],
    this.apiKey,
    this.agentEngineId,
    this.updateIfExists = false,
    this.displayName = '',
    this.description = '',
    this.agentEngineConfigFile = '',
    this.workerPool,
    this.clusterName,
    this.serviceType = 'ClusterIP',
    this.validateAgentImport = true,
    this.warnings = const <String>[],
    required this.extraArgs,
    required this.dryRun,
  });

  /// The selected deployment backend.
  final DeployTarget target;

  /// The service or cluster name to deploy.
  final String service;

  /// The Google Cloud project identifier.
  final String project;

  /// The deployment region.
  final String region;

  /// The container image reference.
  final String image;

  /// Optional Google Cloud service account email used as the runtime identity.
  final String? serviceAccount;

  /// Optional path to the agent source folder.
  final String? agentFolder;

  /// Optional app name of the ADK API server.
  final String? appName;

  /// Optional temp folder for generated deployment source files.
  final String? tempFolder;

  /// Port of the ADK API server.
  final int port;

  /// Whether to enable Cloud Trace.
  final bool traceToCloud;

  /// Whether to enable OpenTelemetry export to GCP.
  final bool otelToCloud;

  /// Whether to deploy the ADK Web UI alongside the API server.
  final bool withUi;

  /// Optional ADK version used in deployment.
  final String? adkVersion;

  /// Optional Python version used in container base image.
  final String? pythonVersion;

  /// Logging level (`DEBUG`, `INFO`, `WARNING`, `ERROR`, `CRITICAL`).
  final String logLevel;

  /// Allowed CORS origins.
  final List<String> allowOrigins;

  /// Optional session service URI.
  final String? sessionServiceUri;

  /// Optional artifact service URI.
  final String? artifactServiceUri;

  /// Optional memory service URI.
  final String? memoryServiceUri;

  /// Whether local `.adk` storage is enabled.
  final bool useLocalStorage;

  /// Whether A2A protocol endpoint is enabled.
  final bool a2a;

  /// Comma-separated list of trigger sources (`pubsub`, `eventarc`).
  final String? triggerSources;

  /// Expected audience for Google-signed OIDC bearer tokens on `/trigger/*`.
  final String? triggerOidcAudience;

  /// Comma-separated list of allowed service account emails on `/trigger/*`.
  final String? triggerOidcServiceAccounts;

  /// Whether to enable the Cloud Run sandbox for code execution.
  final bool withCloudRunSandbox;

  /// Additional local package paths staged into `/app/<basename>`.
  final List<String> extraPackages;

  /// Provider-specific `KEY=VALUE` arguments (`-a` / `--provider-args`).
  final List<String> providerArgs;

  /// Environment variables (`-e` / `--env`) set on the deployed service.
  final List<String> envVars;

  /// Optional Express Mode API key for Agent Engine deployments.
  final String? apiKey;

  /// Optional Agent Engine instance ID to update.
  final String? agentEngineId;

  /// Whether to update a single matching Agent Engine runtime in place when
  /// [agentEngineId] is not provided.
  final bool updateIfExists;

  /// Display name of the agent in Agent Engine.
  final String displayName;

  /// Description of the agent in Agent Engine.
  final String description;

  /// Optional `.agent_engine_config.json` path.
  final String agentEngineConfigFile;

  /// Optional Cloud Build private worker pool resource name.
  final String? workerPool;

  /// Optional GKE cluster name.
  final String? clusterName;

  /// Kubernetes Service type for GKE deployments (`ClusterIP` or `LoadBalancer`).
  final String serviceType;

  /// Whether container startup validates importing the agent before binding `PORT`.
  final bool validateAgentImport;

  /// Non-fatal warnings generated while parsing options.
  final List<String> warnings;

  /// Extra arguments forwarded to `gcloud`.
  final List<String> extraArgs;

  /// Whether command execution is skipped and only printed.
  final bool dryRun;
}

/// Signature for pluggable command execution in deploy workflows.
typedef DeployCommandRunner =
    Future<int> Function(
      List<String> command, {
      required IOSink out,
      required IOSink err,
      required Map<String, String> environment,
    });

/// Signature for pluggable process execution in multi-step deploy workflows.
typedef DeployProcessRunner =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
    });

/// Testing override for multi-step deploy process execution.
@visibleForTesting
DeployProcessRunner? deployProcessRunnerTestingOverride;

/// Usage text printed by `adk deploy --help`.
const String deployUsage = '''
Usage: adk deploy [target] [options] [agent] [-- <gcloud args...>]

Commands / Targets:
  cloud_run      Deploys an agent to Cloud Run.
  docker         Deploys an agent to a local Docker container.
  agent_engine   Deploys an agent to Agent Engine.
  gke            Deploys an agent to GKE.

Options:
      --target                           Deploy target: cloud_run | docker | agent_engine | gke (default: cloud_run)
      --service, --service_name          Service/cluster name (default: adk-default-service-name)
      --app_name                         App name of the ADK API server
      --project                          Google Cloud project id (default: GOOGLE_CLOUD_PROJECT)
      --region                           Google Cloud region (default: us-central1)
      --image                            Container image (default: gcr.io/<project>/adk-service:latest)
      --port, -p                         Port of the ADK API server (default: 8000)
      --temp_folder                      Temp folder for generated deployment source files
      --trace_to_cloud / --no-trace_to_cloud
                                         Enable Cloud Trace
      --otel_to_cloud                    Enable OpenTelemetry export to GCP
      --with_ui                          Deploy ADK Web UI (development/testing only)
      --adk_version                      ADK version used in deployment
      --python_version, --python-version Python version used in container image (default: 3.11)
      --log_level, --verbosity           Logging level: DEBUG | INFO | WARNING | ERROR | CRITICAL
      --allow_origins                    Allowed CORS origins (repeatable or comma-separated)
      --a2a                              Enable A2A protocol endpoint
      --session_service_uri              URI of the session service
      --artifact_service_uri             URI of the artifact service
      --memory_service_uri               URI of the memory service
      --use_local_storage / --no_use_local_storage
                                         Enable or disable local .adk storage
      --trigger_sources                  Comma-separated trigger sources (pubsub,eventarc)
      --trigger_oidc_audience            Expected OIDC audience for /trigger/* endpoints
      --trigger_oidc_service_accounts    Allowed service account emails for /trigger/* endpoints
      --with_cloud_run_sandbox           Enable Cloud Run sandbox for code execution
      --extra_packages                   Additional local package paths to stage (repeatable)
  -a, --provider-args                    Provider-specific KEY=VALUE arguments (repeatable)
  -e, --env                              Environment variable KEY=VALUE (repeatable)
      --api_key                          API key for Agent Engine Express Mode
      --agent_engine_id                  Agent Engine instance ID to update
      --update_if_exists                 Update existing Agent Engine runtime with same display name
      --display_name                     Display name of the agent in Agent Engine
      --description                      Description of the agent in Agent Engine
      --agent_engine_config_file         Filepath to .agent_engine_config.json
      --worker_pool                      Cloud Build private worker pool resource name
      --service_account                  Service account email for the deployed runtime
      --cluster_name                     GKE cluster name
      --service_type                     Kubernetes Service type: ClusterIP | LoadBalancer (default: ClusterIP)
      --validate-agent-import / --no-validate-agent-import
                                         Validate agent import on container startup (default: enabled)
      --skip-agent-import-validation     Deprecated alias for --no-validate-agent-import
      --dry-run                          Print deploy command only, do not execute
  -h, --help                             Show this help message
''';

const Set<String> _reservedExtraPackageNames = <String>{
  'agent',
  'agents',
  'src',
  'lib',
  'bin',
  'include',
  'share',
  'pyvenv.cfg',
  'Dockerfile',
  'deployment.yaml',
};

final RegExp _extraPackageNamePattern = RegExp(r'^[A-Za-z0-9._-]+$');

/// Validates a staged extra-package basename for safe container copy/install.
///
/// Rejects empty strings, `.` and `..`, reserved staging names, and characters
/// outside `[A-Za-z0-9._-]`.
String validateExtraPackageName(String name) {
  if (name.isEmpty ||
      name == '.' ||
      name == '..' ||
      !_extraPackageNamePattern.hasMatch(name)) {
    throw ArgumentError.value(
      name,
      'name',
      "Invalid --extra_packages name '$name': only alphanumeric characters, dots, hyphens, and underscores are allowed.",
    );
  }
  if (_reservedExtraPackageNames.contains(name)) {
    throw ArgumentError.value(
      name,
      'name',
      "Invalid --extra_packages name '$name': reserved staging name.",
    );
  }
  return name;
}

/// Minimum `google-adk` version that supports startup `AgentLoader` validation.
const String agentLoaderMinVersion = '2.0.0';

/// Returns whether startup agent import validation should be enabled for
/// [adkVersion] given [skipAgentImportValidation].
bool shouldValidateAgentImportOnStartup({
  required bool skipAgentImportValidation,
  required String adkVersion,
}) {
  if (skipAgentImportValidation) {
    return false;
  }
  return _compareSemver(adkVersion, agentLoaderMinVersion) >= 0;
}

/// Resolves whether startup agent import validation should be enabled for an
/// Agent Engine deployment targeting [adkVersion], emitting a warning when
/// validation is requested for `adkVersion < 2.0.0`.
bool resolveAgentEngineValidateAgentImport({
  required bool validateAgentImport,
  required String? adkVersion,
  IOSink? out,
  IOSink? err,
}) {
  final String effectiveAdkVersion =
      (adkVersion != null && adkVersion.trim().isNotEmpty)
      ? adkVersion.trim()
      : adkPackageVersion;
  final bool resolved = shouldValidateAgentImportOnStartup(
    skipAgentImportValidation: !validateAgentImport,
    adkVersion: effectiveAdkVersion,
  );
  if (validateAgentImport && !resolved) {
    (err ?? out)?.writeln(
      'Omitting startup agent import validation as it requires '
      'adk_version $agentLoaderMinVersion or later, and '
      '$effectiveAdkVersion was requested',
    );
  }
  return resolved;
}

/// Resolves the container Python version for an Agent Engine deployment.
///
/// Precedence is: explicit CLI [pythonVersion] > `python_version` in
/// [agentConfig] (`.agent_engine_config.json`) > [defaultPythonVersion].
/// Pops any `python_version` entry from [agentConfig] so it is not forwarded to
/// the Agent Engine API.
String resolvePythonVersionFromAgentConfig(
  Map<String, Object?> agentConfig,
  String? pythonVersion, {
  IOSink? out,
}) {
  final Object? rawConfigPythonVersion = agentConfig.remove('python_version');
  String? configPythonVersion;
  if (rawConfigPythonVersion != null) {
    if (rawConfigPythonVersion is! String) {
      throw ArgumentError(
        'python_version in agent platform config must be a string.',
      );
    }
    configPythonVersion = validatePythonVersion(rawConfigPythonVersion);
  }
  if (pythonVersion != null) {
    final String validated = validatePythonVersion(pythonVersion);
    if (configPythonVersion != null && configPythonVersion != validated) {
      out?.writeln(
        'Overriding python_version in agent platform config with $validated',
      );
    }
    return validated;
  }
  return configPythonVersion ?? defaultPythonVersion;
}

int _compareSemver(String a, String b) {
  List<int> parseParts(String v) {
    final String core = v.split(RegExp(r'[-+]')).first;
    return core
        .split('.')
        .map((String part) => int.tryParse(part) ?? 0)
        .toList(growable: false);
  }

  final List<int> pa = parseParts(a);
  final List<int> pb = parseParts(b);
  final int len = pa.length > pb.length ? pa.length : pb.length;
  for (int i = 0; i < len; i++) {
    final int va = i < pa.length ? pa[i] : 0;
    final int vb = i < pb.length ? pb[i] : 0;
    if (va != vb) {
      return va.compareTo(vb);
    }
  }
  return 0;
}

bool _pyprojectDeclaresInstallableProject(String content) {
  bool declaresProjectOrBuildSystem = false;
  bool inMultiLineBasic = false;
  bool inMultiLineLiteral = false;
  int bracketDepth = 0;

  for (final String rawLine in content.split(RegExp(r'\r?\n'))) {
    final String trimmed = rawLine.trim();
    if (inMultiLineBasic) {
      if (trimmed.contains('"""')) {
        inMultiLineBasic = false;
      }
      continue;
    }
    if (inMultiLineLiteral) {
      if (trimmed.contains("'''")) {
        inMultiLineLiteral = false;
      }
      continue;
    }
    if (trimmed.isEmpty || trimmed.startsWith('#')) {
      continue;
    }

    // Strip inline comments outside quotes.
    String line = trimmed;
    bool inSingle = false;
    bool inDouble = false;
    bool escaped = false;
    for (int i = 0; i < trimmed.length; i++) {
      final String ch = trimmed[i];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (inDouble && ch == r'\') {
        escaped = true;
        continue;
      }
      if (!inSingle && ch == '"') {
        inDouble = !inDouble;
      } else if (!inDouble && ch == "'") {
        inSingle = !inSingle;
      } else if (!inSingle && !inDouble && ch == '#') {
        line = trimmed.substring(0, i).trimRight();
        break;
      }
    }
    if (line.isEmpty) {
      continue;
    }

    if (bracketDepth == 0 && line.startsWith('[')) {
      final bool isArrayTable = line.startsWith('[[');
      if (isArrayTable ? !line.endsWith(']]') : !line.endsWith(']')) {
        // Malformed TOML table header.
        return false;
      }
      final String header = line
          .substring(isArrayTable ? 2 : 1, line.length - (isArrayTable ? 2 : 1))
          .trim();
      if (header.isEmpty || header.contains('[') || header.contains(']')) {
        return false;
      }
      final String rootTable = header
          .split('.')
          .first
          .trim()
          .replaceAll('"', '')
          .replaceAll("'", '');
      if (rootTable == 'project' || rootTable == 'build-system') {
        declaresProjectOrBuildSystem = true;
      }
      continue;
    }

    if (bracketDepth == 0) {
      final int eqIndex = line.indexOf('=');
      if (eqIndex <= 0) {
        // Malformed TOML key-value line.
        return false;
      }
      final String key = line.substring(0, eqIndex).trim();
      final String rootKey = key
          .split('.')
          .first
          .trim()
          .replaceAll('"', '')
          .replaceAll("'", '');
      if (rootKey == 'project' || rootKey == 'build-system') {
        declaresProjectOrBuildSystem = true;
      }
      final String valuePart = line.substring(eqIndex + 1).trim();
      if (valuePart.startsWith('"""') &&
          valuePart.indexOf('"""', 3) == -1) {
        inMultiLineBasic = true;
        continue;
      }
      if (valuePart.startsWith("'''") &&
          valuePart.indexOf("'''", 3) == -1) {
        inMultiLineLiteral = true;
        continue;
      }
    }

    for (int i = 0; i < line.length; i++) {
      final String ch = line[i];
      if (ch == '[' || ch == '{') {
        bracketDepth++;
      } else if (ch == ']' || ch == '}') {
        bracketDepth--;
      }
    }
  }

  if (inMultiLineBasic || inMultiLineLiteral || bracketDepth != 0) {
    return false;
  }
  return declaresProjectOrBuildSystem;
}

/// Returns whether [dirPath] is a Python project directory that pip can install.
///
/// A directory is an installable project when it has a `setup.py`, or a
/// `pyproject.toml` that declares `[build-system]` or `[project]`. A
/// `pyproject.toml` that only holds tool settings, or cannot be parsed, does
/// not make it one.
bool isInstallableProject(String dirPath) {
  final String sep = Platform.pathSeparator;
  if (File('$dirPath${sep}setup.py').existsSync()) {
    return true;
  }
  final File pyprojectFile = File('$dirPath${sep}pyproject.toml');
  if (!pyprojectFile.existsSync()) {
    return false;
  }
  try {
    return _pyprojectDeclaresInstallableProject(
      pyprojectFile.readAsStringSync(),
    );
  } on Object {
    return false;
  }
}

bool _isInstallableArchive(String nameOrPath) {
  final String lower = nameOrPath.toLowerCase();
  return lower.endsWith('.whl') ||
      lower.endsWith('.tar.gz') ||
      lower.endsWith('.tgz') ||
      lower.endsWith('.zip');
}

/// Returns `true` when [packagePath] is an installable package directory
/// (`setup.py`, or `pyproject.toml` declaring `[project]` or `[build-system]`,
/// without a root `__init__.py`) or a wheel/archive file.
bool isInstallableExtraPackage(String packagePath) {
  final FileSystemEntityType entityType = FileSystemEntity.typeSync(packagePath);
  if (entityType == FileSystemEntityType.directory) {
    final String sep = Platform.pathSeparator;
    final bool hasRootInit = File('$packagePath${sep}__init__.py').existsSync();
    return isInstallableProject(packagePath) && !hasRootInit;
  }
  if (entityType == FileSystemEntityType.file) {
    return _isInstallableArchive(packagePath);
  }
  return false;
}

/// Stages [extraPackages] into [targetTempDir] (or [stagingDirPath]) and returns
/// the categorized lists of plain and installable package basenames.
({List<String> plainPackages, List<String> installablePackages})
stageExtraPackages({
  Directory? targetTempDir,
  String? stagingDirPath,
  required List<String> extraPackages,
}) {
  if (extraPackages.isEmpty) {
    return (
      plainPackages: const <String>[],
      installablePackages: const <String>[],
    );
  }
  validateExtraPackages(extraPackages);
  final String resolvedStagingDir =
      targetTempDir?.path ?? stagingDirPath ?? Directory.systemTemp.path;
  final List<String> plainPackages = <String>[];
  final List<String> installablePackages = <String>[];

  for (final String rawPath in extraPackages) {
    final String trimmed = rawPath.trim();
    final List<String> segments = trimmed
        .replaceAll('\\', '/')
        .split('/')
        .where((String s) => s.isNotEmpty)
        .toList(growable: false);
    final String basename = validateExtraPackageName(segments.last);
    final FileSystemEntityType entityType = FileSystemEntity.typeSync(trimmed);
    final String destPath =
        '$resolvedStagingDir${Platform.pathSeparator}$basename';
    if (entityType == FileSystemEntityType.directory) {
      _copyExtraPackageDirectorySync(Directory(trimmed), Directory(destPath));
    } else if (entityType == FileSystemEntityType.file) {
      File(destPath).parent.createSync(recursive: true);
      File(trimmed).copySync(destPath);
    }
    if (isInstallableExtraPackage(trimmed)) {
      installablePackages.add(basename);
    } else {
      plainPackages.add(basename);
    }
  }

  return (
    plainPackages: plainPackages,
    installablePackages: installablePackages,
  );
}

/// Builds the Dockerfile setup instructions for staged extra packages.
///
/// Installable distributions (wheels, source archives, and project directories
/// without a root `__init__.py`) are copied to `/tmp/extra_packages/<name>`
/// and installed with `pip install`. Plain modules and package directories are
/// copied to `/app/<name>` and exposed via `PYTHONPATH`.
String buildExtraPackagesSetup({
  List<String> plainPackages = const <String>[],
  List<String> installablePackages = const <String>[],
  List<String>? copyLines,
  List<String>? installableNames,
  List<String> nonInstallableNames = const <String>[],
}) {
  final List<String> effectiveInstallable =
      installableNames ?? installablePackages;
  final List<String> effectivePlain = nonInstallableNames.isNotEmpty
      ? nonInstallableNames
      : plainPackages;
  final List<String> effectiveCopyLines =
      copyLines ??
      <String>[
        for (final String name in effectivePlain)
          'COPY --chown=myuser:myuser "${validateExtraPackageName(name)}" "/app/${validateExtraPackageName(name)}"',
        for (final String name in effectiveInstallable)
          'COPY --chown=myuser:myuser "${validateExtraPackageName(name)}" "/tmp/extra_packages/${validateExtraPackageName(name)}"',
      ];
  if (effectiveCopyLines.isEmpty &&
      effectiveInstallable.isEmpty &&
      effectivePlain.isEmpty) {
    return '';
  }
  final List<String> lines = <String>[
    '# Copy extra packages - Start',
    ...effectiveCopyLines,
  ];
  if (effectiveInstallable.isNotEmpty) {
    final List<String> installTargets = effectiveInstallable
        .map(
          (String name) =>
              '/tmp/extra_packages/${validateExtraPackageName(name)}',
        )
        .toList();
    lines.add('RUN ${toExecForm(<String>['pip', 'install', ...installTargets])}');
  }
  if (effectivePlain.isNotEmpty) {
    for (final String name in effectivePlain) {
      validateExtraPackageName(name);
    }
    lines.add(r'ENV PYTHONPATH="/app:$PYTHONPATH"');
  }
  lines.add('# Copy extra packages - End');
  return lines.join('\n');
}

/// Returns the post-requirements `RUN` instruction that force-reinstalls extra
/// packages without dependencies so `--extra_packages` overrides packages
/// installed by `install_adk` or `requirements.txt`.
String buildExtraPackagesReinstall({
  required List<String> stagedExtraPackages,
  required String buildContext,
  required bool hasRequirements,
}) {
  if (stagedExtraPackages.isEmpty) {
    return '';
  }
  final String sep = Platform.pathSeparator;
  final List<String> reinstallTargets = <String>[];
  for (final String base in stagedExtraPackages) {
    final String safeBase = validateExtraPackageName(base);
    final String stagedPath = '$buildContext$sep$safeBase';
    final FileSystemEntityType entityType = FileSystemEntity.typeSync(
      stagedPath,
    );
    if (entityType == FileSystemEntityType.directory) {
      if (!hasRequirements) {
        continue;
      }
      final bool hasRootInit = File(
        '$stagedPath${sep}__init__.py',
      ).existsSync();
      if (isInstallableProject(stagedPath) && !hasRootInit) {
        reinstallTargets.add('/tmp/extra_packages/$safeBase');
      }
    } else if (safeBase.toLowerCase().endsWith('.whl') ||
        (hasRequirements && _isInstallableArchive(safeBase))) {
      reinstallTargets.add('/tmp/extra_packages/$safeBase');
    }
  }
  if (reinstallTargets.isEmpty) {
    return '';
  }
  return 'RUN ${jsonEncode(<String>['pip', 'install', '--force-reinstall', '--no-deps', ...reinstallTargets])}';
}

void _copyExtraPackageDirectorySync(Directory source, Directory destination) {
  if (!destination.existsSync()) {
    destination.createSync(recursive: true);
  }
  for (final FileSystemEntity entity in source.listSync(followLinks: false)) {
    final String name =
        entity.uri.pathSegments.where((String s) => s.isNotEmpty).last;
    if (entity is Directory) {
      _copyExtraPackageDirectorySync(
        entity,
        Directory('${destination.path}${Platform.pathSeparator}$name'),
      );
    } else if (entity is File) {
      entity.copySync('${destination.path}${Platform.pathSeparator}$name');
    }
  }
}

final RegExp _serviceAccountEmailPattern = RegExp(
  r'^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$',
);

/// Validates that [serviceAccount] is a well-formed email address.
///
/// Throws an [ArgumentError] when [serviceAccount] is non-null and invalid.
void validateServiceAccountEmail(String? serviceAccount) {
  if (serviceAccount == null) {
    return;
  }
  if (!_serviceAccountEmailPattern.hasMatch(serviceAccount)) {
    throw ArgumentError(
      'Invalid service account email format: $serviceAccount',
    );
  }
}

/// Validates `--extra_packages` paths against traversal, reserved names, and collisions.
///
/// Throws an [ArgumentError] when any entry is invalid or collides.
void validateExtraPackages(List<String> extraPackages) {
  final Set<String> seenBasenames = <String>{};
  for (final String rawPath in extraPackages) {
    final String trimmed = rawPath.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('--extra_packages entry cannot be empty.');
    }
    final List<String> segments = trimmed
        .replaceAll('\\', '/')
        .split('/')
        .where((String s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.contains('..') || segments.isEmpty) {
      throw ArgumentError(
        "Invalid --extra_packages path '$rawPath': parent directory traversal ('..') is not allowed.",
      );
    }
    final String basename = segments.last;
    if (basename == '.' || basename == '..') {
      throw ArgumentError("Invalid --extra_packages path '$rawPath'.");
    }
    if (_reservedExtraPackageNames.contains(basename)) {
      throw ArgumentError(
        "Invalid --extra_packages name '$basename': reserved staging name.",
      );
    }
    validateExtraPackageName(basename);
    if (!seenBasenames.add(basename)) {
      throw ArgumentError(
        "Duplicate --extra_packages basename '$basename': each staged package must have a distinct top-level name.",
      );
    }
  }
}

/// Runs the deploy CLI command and returns a process-compatible exit code.
///
/// Returns `0` for help and successful dry-runs, `64` for invalid arguments,
/// and `1` for runtime failures while resolving options.
///
/// ```dart
/// final exitCode = await runDeployCommand([
///   'cloud_run',
///   '--project=my-gcp-project',
///   '--service=my-agent',
///   '--dry-run',
/// ]);
/// ```
/// Optional testing override for [defaultDeployRunner] in [runDeployCommand].
@visibleForTesting
DeployCommandRunner? defaultDeployRunnerTestingOverride;

/// Optional testing override for creating [HttpAgentEngineRuntimesClient]
/// instances inside [runDeployCommand].
@visibleForTesting
AgentEngineRuntimesClient Function(
  String project,
  String region,
  Map<String, String> environment,
)?
agentEngineRuntimesClientFactoryTestingOverride;

String _formatDuplicateDisplayNameWarning({
  required List<AgentEngineRuntimeInfo> matches,
  required String displayName,
  required String project,
  required String region,
}) {
  final String candidates = matches.map(formatAgentEngineRuntime).join('\n');
  return 'WARNING: ${matches.length} Agent Runtime(s) with display name '
      '"$displayName" already exist in '
      '$project/$region; a NEW instance will be created:\n'
      '$candidates\n'
      'To update in place, re-run with --agent_engine_id=<ID> '
      '(--update_if_exists only works once extra duplicates are '
      'deleted down to a single instance).';
}

Future<void> _warnBestEffortDuplicateDisplayNames({
  required AgentEngineRuntimesClient client,
  required DeployCliOptions options,
  required IOSink err,
}) async {
  try {
    String? resolvedDisplayName;
    if ((options.agentFolder != null &&
            options.agentFolder!.trim().isNotEmpty) ||
        options.agentEngineConfigFile.trim().isNotEmpty) {
      final Map<String, Object?> agentConfig = resolveAgentEngineConfig(
        agentFolder: options.agentFolder ?? '.',
        agentEngineConfigFile: options.agentEngineConfigFile,
        displayName: options.displayName,
        description: options.description,
        appName: options.appName,
      );
      final Object? candidate = agentConfig['display_name'];
      if (candidate is String && candidate.isNotEmpty) {
        resolvedDisplayName = candidate;
      }
    } else if (options.displayName.isNotEmpty) {
      resolvedDisplayName = options.displayName;
    }
    final List<AgentEngineRuntimeInfo> matches =
        await findAgentEngineRuntimesByDisplayName(
          client,
          resolvedDisplayName,
          raiseOnError: false,
        );
    if (matches.isNotEmpty && resolvedDisplayName != null) {
      err.writeln(
        _formatDuplicateDisplayNameWarning(
          matches: matches,
          displayName: resolvedDisplayName,
          project: options.project,
          region: options.region,
        ),
      );
    }
  } on Object {
    // Best-effort warning must never block default deployments.
  }
}

/// Runs the deploy CLI command and returns a process-compatible exit code.
///
/// Returns `0` for help and successful dry-runs, `64` for invalid arguments,
/// and `1` for runtime failures while resolving options.
Future<int> runDeployCommand(
  List<String> args, {
  IOSink? outSink,
  IOSink? errSink,
  Map<String, String>? environment,
  DeployCommandRunner? commandRunner,
  DeployProcessRunner? processRunner,
  AgentEngineRuntimesClient? agentEngineClient,
}) async {
  final IOSink out = outSink ?? stdout;
  final IOSink err = errSink ?? stderr;
  final Map<String, String> env = environment ?? Platform.environment;

  final int separatorIndex = args.indexOf('--');
  final List<String> adkArgs = separatorIndex == -1
      ? args
      : args.sublist(0, separatorIndex);
  if (adkArgs.any((String arg) => arg == '--help' || arg == '-h')) {
    out.writeln(deployUsage);
    return 0;
  }

  final DeployCliOptions options;
  try {
    options = _parseDeployOptions(args, env: env);
  } on StateError catch (error) {
    err.writeln(error.message);
    return 1;
  } on ArgumentError catch (error) {
    err.writeln('${error.message}');
    err.writeln(deployUsage);
    return 64;
  }

  for (final String warning in options.warnings) {
    err.writeln(warning);
  }

  if (options.target == DeployTarget.agentEngine) {
    final bool canUseDefaultHttpClient =
        agentEngineClient == null &&
        !options.dryRun &&
        commandRunner == null &&
        options.project.isNotEmpty &&
        options.region.isNotEmpty;
    final bool shouldDeployViaHttpClient =
        agentEngineClient != null ||
        (canUseDefaultHttpClient && options.updateIfExists);
    final AgentEngineRuntimesClient? effectiveClient =
        agentEngineClient ??
        (shouldDeployViaHttpClient
            ? (agentEngineRuntimesClientFactoryTestingOverride?.call(
                    options.project,
                    options.region,
                    env,
                  ) ??
                  HttpAgentEngineRuntimesClient(
                    project: options.project,
                    region: options.region,
                    environment: env,
                  ))
            : null);
    if (effectiveClient != null && !options.dryRun) {
      try {
        await deployToAgentEngine(
          client: effectiveClient,
          agentFolder: options.agentFolder,
          project: options.project,
          region: options.region,
          appName: options.appName,
          agentEngineId: options.agentEngineId,
          displayName: options.displayName,
          description: options.description,
          agentEngineConfigFile: options.agentEngineConfigFile,
          updateIfExists: options.updateIfExists,
          adkVersion: options.adkVersion,
          pythonVersion: options.pythonVersion,
          validateAgentImport: options.validateAgentImport,
          otelToCloud: options.otelToCloud,
          apiKey: options.apiKey,
          envVars: _parseDeployEnvVars(options.envVars),
          out: out,
          err: err,
        );
        return 0;
      } on AgentEngineDeployException catch (error) {
        err.writeln(error.message);
        return 1;
      } on ArgumentError catch (error) {
        err.writeln('${error.message}');
        err.writeln(deployUsage);
        return 64;
      } finally {
        if (agentEngineClient == null &&
            effectiveClient is HttpAgentEngineRuntimesClient) {
          effectiveClient.close();
        }
      }
    }
    if (options.updateIfExists &&
        (options.project.isEmpty || options.region.isEmpty)) {
      err.writeln(
        '--update_if_exists requires a Google Cloud project and region '
        '(not supported in Express Mode); replace --update_if_exists with '
        '--agent_engine_id, or pass --project and --region.',
      );
      return 1;
    }
    if (canUseDefaultHttpClient &&
        !options.updateIfExists &&
        (options.agentEngineId == null ||
            options.agentEngineId!.trim().isEmpty)) {
      final AgentEngineRuntimesClient duplicateCheckClient =
          agentEngineRuntimesClientFactoryTestingOverride?.call(
            options.project,
            options.region,
            env,
          ) ??
          HttpAgentEngineRuntimesClient(
            project: options.project,
            region: options.region,
            environment: env,
          );
      try {
        await _warnBestEffortDuplicateDisplayNames(
          client: duplicateCheckClient,
          options: options,
          err: err,
        );
      } finally {
        if (duplicateCheckClient is HttpAgentEngineRuntimesClient) {
          duplicateCheckClient.close();
        }
      }
    }
  }

  final DeployCommand command = DeployCommand(
    service: options.service,
    project: options.project,
    region: options.region,
    image: options.image,
    serviceAccount: options.serviceAccount,
    agentFolder: options.agentFolder,
    appName: options.appName,
    tempFolder: options.tempFolder,
    port: options.port,
    traceToCloud: options.traceToCloud,
    otelToCloud: options.otelToCloud,
    withUi: options.withUi,
    adkVersion: options.adkVersion,
    pythonVersion: options.pythonVersion,
    logLevel: options.logLevel,
    allowOrigins: options.allowOrigins,
    sessionServiceUri: options.sessionServiceUri,
    artifactServiceUri: options.artifactServiceUri,
    memoryServiceUri: options.memoryServiceUri,
    useLocalStorage: options.useLocalStorage,
    a2a: options.a2a,
    triggerSources: options.triggerSources,
    triggerOidcAudience: options.triggerOidcAudience,
    triggerOidcServiceAccounts: options.triggerOidcServiceAccounts,
    withCloudRunSandbox: options.withCloudRunSandbox,
    extraPackages: options.extraPackages,
    providerArgs: options.providerArgs,
    envVars: options.envVars,
    apiKey: options.apiKey,
    agentEngineId: options.agentEngineId,
    updateIfExists: options.updateIfExists,
    displayName: options.displayName,
    description: options.description,
    agentEngineConfigFile: options.agentEngineConfigFile,
    workerPool: options.workerPool,
    clusterName: options.clusterName,
    serviceType: options.serviceType,
    validateAgentImport: options.validateAgentImport,
    extraArgs: options.extraArgs,
  );
  final List<String> gcloudCommand;
  try {
    gcloudCommand = switch (options.target) {
      DeployTarget.cloudRun => toCloudRun(command),
      DeployTarget.docker => toDocker(command),
      DeployTarget.agentEngine => toAgentEngine(command, out: out, err: err),
      DeployTarget.gke => toGke(command),
    };
  } on ArgumentError catch (error) {
    err.writeln('${error.message}');
    err.writeln(deployUsage);
    return 64;
  }

  if (options.dryRun) {
    if (options.target == DeployTarget.gke) {
      for (final List<String> step in toGkePlan(command)) {
        out.writeln(step.join(' '));
      }
    } else {
      out.writeln(gcloudCommand.join(' '));
    }
    return 0;
  }

  final DeployCommandRunner? customRunner =
      commandRunner ?? defaultDeployRunnerTestingOverride;
  if (customRunner != null) {
    return customRunner(gcloudCommand, out: out, err: err, environment: env);
  }

  final DeployProcessRunner effectiveProcessRunner =
      processRunner ?? deployProcessRunnerTestingOverride ?? _defaultProcessRunner;
  try {
    switch (options.target) {
      case DeployTarget.cloudRun:
        await executeCloudRunDeploy(
          command,
          processRunner: effectiveProcessRunner,
          out: out,
          err: err,
        );
        return 0;
      case DeployTarget.docker:
        await executeDockerDeploy(
          command,
          processRunner: effectiveProcessRunner,
          out: out,
          err: err,
        );
        return 0;
      case DeployTarget.agentEngine:
        await executeAgentEngineDeploy(
          command,
          client: agentEngineClient,
          processRunner: effectiveProcessRunner,
          out: out,
          err: err,
        );
        return 0;
      case DeployTarget.gke:
        await executeGkeDeploy(
          command,
          processRunner: effectiveProcessRunner,
          out: out,
          err: err,
        );
        return 0;
    }
  } on ProcessException catch (error) {
    err.writeln('Deploy failed: ${error.message}');
    return error.errorCode == 0 ? 1 : error.errorCode;
  } on ArgumentError catch (error) {
    err.writeln('${error.message}');
    err.writeln(deployUsage);
    return 64;
  } on Object catch (error) {
    err.writeln('Deploy failed: $error');
    return 1;
  }
}

/// Parses [args] into a typed [DeployCliOptions] instance.
DeployCliOptions parseDeployCliOptions(
  List<String> args, {
  Map<String, String>? env,
}) {
  return _parseDeployOptions(args, env: env ?? Platform.environment);
}

DeployCliOptions _parseDeployOptions(
  List<String> args, {
  required Map<String, String> env,
}) {
  String targetRaw = 'cloud_run';
  bool targetExplicitlySet = false;
  bool positionalTargetConsumed = false;
  String service = 'adk-default-service-name';
  String? project;
  String region = 'us-central1';
  String? image;
  String? serviceAccount;
  String? agentFolder;
  String? appName;
  String? tempFolder;
  int port = 8000;
  bool traceToCloud = false;
  bool otelToCloud = false;
  bool withUi = false;
  String? adkVersion;
  String? pythonVersion;
  String logLevel = 'INFO';
  final List<String> allowOrigins = <String>[];
  String? sessionServiceUri;
  String? artifactServiceUri;
  String? memoryServiceUri;
  String? deprecatedSessionDbUrl;
  String? deprecatedArtifactStorageUri;
  bool? explicitUseLocalStorage;
  bool a2a = false;
  String? triggerSources;
  String? triggerOidcAudience;
  String? triggerOidcServiceAccounts;
  bool withCloudRunSandbox = false;
  final List<String> extraPackages = <String>[];
  final List<String> providerArgs = <String>[];
  final List<String> envVars = <String>[];
  String? apiKey;
  String? agentEngineId;
  bool updateIfExists = false;
  String displayName = '';
  String description = '';
  String agentEngineConfigFile = '';
  String? workerPool;
  String? clusterName;
  String serviceType = 'ClusterIP';
  bool? explicitValidateAgentImport;
  bool skipAgentImportValidation = false;
  bool dryRun = false;
  final List<String> warnings = <String>[];
  final List<String> extraArgs = <String>[];
  bool forwardingOnly = false;

  for (int i = 0; i < args.length; i += 1) {
    final String arg = args[i];
    if (forwardingOnly) {
      extraArgs.add(arg);
      continue;
    }
    if (arg == '--') {
      forwardingOnly = true;
      continue;
    }
    if (arg == '--target') {
      targetRaw = _nextArg(args, i, '--target');
      targetExplicitlySet = true;
      i += 1;
      continue;
    }
    if (arg.startsWith('--target=')) {
      targetRaw = arg.substring('--target='.length);
      targetExplicitlySet = true;
      continue;
    }
    if (arg == '--service' || arg == '--service_name' || arg == '--service-name') {
      service = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--service=')) {
      service = arg.substring('--service='.length);
      continue;
    }
    if (arg.startsWith('--service_name=')) {
      service = arg.substring('--service_name='.length);
      continue;
    }
    if (arg.startsWith('--service-name=')) {
      service = arg.substring('--service-name='.length);
      continue;
    }
    if (arg == '--app_name' || arg == '--app-name') {
      appName = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--app_name=')) {
      appName = arg.substring('--app_name='.length);
      continue;
    }
    if (arg.startsWith('--app-name=')) {
      appName = arg.substring('--app-name='.length);
      continue;
    }
    if (arg == '--temp_folder' || arg == '--temp-folder') {
      tempFolder = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--temp_folder=')) {
      tempFolder = arg.substring('--temp_folder='.length);
      continue;
    }
    if (arg.startsWith('--temp-folder=')) {
      tempFolder = arg.substring('--temp-folder='.length);
      continue;
    }
    if (arg == '--port' || arg == '-p') {
      final int? parsedPort = int.tryParse(_nextArg(args, i, arg));
      if (parsedPort == null || parsedPort < 0 || parsedPort > 65535) {
        throw ArgumentError('Invalid port for deploy.');
      }
      port = parsedPort;
      i += 1;
      continue;
    }
    if (arg.startsWith('--port=')) {
      final int? parsedPort = int.tryParse(arg.substring('--port='.length));
      if (parsedPort == null || parsedPort < 0 || parsedPort > 65535) {
        throw ArgumentError('Invalid port for deploy.');
      }
      port = parsedPort;
      continue;
    }
    if (arg == '--project') {
      project = _nextArg(args, i, '--project');
      i += 1;
      continue;
    }
    if (arg.startsWith('--project=')) {
      project = arg.substring('--project='.length);
      continue;
    }
    if (arg == '--region') {
      region = _nextArg(args, i, '--region');
      i += 1;
      continue;
    }
    if (arg.startsWith('--region=')) {
      region = arg.substring('--region='.length);
      continue;
    }
    if (arg == '--image') {
      image = _nextArg(args, i, '--image');
      i += 1;
      continue;
    }
    if (arg.startsWith('--image=')) {
      image = arg.substring('--image='.length);
      continue;
    }
    if (arg == '--service_account' || arg == '--service-account') {
      serviceAccount = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--service_account=')) {
      serviceAccount = arg.substring('--service_account='.length);
      continue;
    }
    if (arg.startsWith('--service-account=')) {
      serviceAccount = arg.substring('--service-account='.length);
      continue;
    }
    if (arg == '--trace_to_cloud') {
      traceToCloud = true;
      continue;
    }
    if (arg == '--no-trace_to_cloud' || arg == '--no_trace_to_cloud') {
      traceToCloud = false;
      continue;
    }
    if (arg == '--otel_to_cloud') {
      otelToCloud = true;
      continue;
    }
    if (arg == '--with_ui' || arg == '--with-ui') {
      withUi = true;
      continue;
    }
    if (arg == '--adk_version' || arg == '--adk-version') {
      adkVersion = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--adk_version=')) {
      adkVersion = arg.substring('--adk_version='.length);
      continue;
    }
    if (arg.startsWith('--adk-version=')) {
      adkVersion = arg.substring('--adk-version='.length);
      continue;
    }
    if (arg == '--python_version' || arg == '--python-version') {
      pythonVersion = validatePythonVersion(_nextArg(args, i, arg));
      i += 1;
      continue;
    }
    if (arg.startsWith('--python_version=')) {
      pythonVersion = validatePythonVersion(
        arg.substring('--python_version='.length),
      );
      continue;
    }
    if (arg.startsWith('--python-version=')) {
      pythonVersion = validatePythonVersion(
        arg.substring('--python-version='.length),
      );
      continue;
    }
    if (arg == '--log_level' || arg == '--verbosity') {
      if (arg == '--verbosity') {
        warnings.add(
          'WARNING: Deprecated option --verbosity is used. Please use --log_level instead.',
        );
      }
      logLevel = _validateDeployLogLevel(_nextArg(args, i, arg));
      i += 1;
      continue;
    }
    if (arg.startsWith('--log_level=')) {
      logLevel = _validateDeployLogLevel(arg.substring('--log_level='.length));
      continue;
    }
    if (arg.startsWith('--verbosity=')) {
      warnings.add(
        'WARNING: Deprecated option --verbosity is used. Please use --log_level instead.',
      );
      logLevel = _validateDeployLogLevel(arg.substring('--verbosity='.length));
      continue;
    }
    if (arg == '--allow_origins' || arg == '--allow-origins') {
      allowOrigins.add(_nextArg(args, i, arg));
      i += 1;
      continue;
    }
    if (arg.startsWith('--allow_origins=')) {
      allowOrigins.add(arg.substring('--allow_origins='.length));
      continue;
    }
    if (arg.startsWith('--allow-origins=')) {
      allowOrigins.add(arg.substring('--allow-origins='.length));
      continue;
    }
    if (arg == '--a2a') {
      a2a = true;
      continue;
    }
    if (arg == '--session_service_uri') {
      sessionServiceUri = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--session_service_uri=')) {
      sessionServiceUri = arg.substring('--session_service_uri='.length);
      continue;
    }
    if (arg == '--artifact_service_uri') {
      artifactServiceUri = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--artifact_service_uri=')) {
      artifactServiceUri = arg.substring('--artifact_service_uri='.length);
      continue;
    }
    if (arg == '--memory_service_uri') {
      memoryServiceUri = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--memory_service_uri=')) {
      memoryServiceUri = arg.substring('--memory_service_uri='.length);
      continue;
    }
    if (arg == '--session_db_url') {
      warnings.add(
        'WARNING: Deprecated option --session_db_url is used. Please use --session_service_uri instead.',
      );
      deprecatedSessionDbUrl = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--session_db_url=')) {
      warnings.add(
        'WARNING: Deprecated option --session_db_url is used. Please use --session_service_uri instead.',
      );
      deprecatedSessionDbUrl = arg.substring('--session_db_url='.length);
      continue;
    }
    if (arg == '--artifact_storage_uri') {
      warnings.add(
        'WARNING: Deprecated option --artifact_storage_uri is used. Please use --artifact_service_uri instead.',
      );
      deprecatedArtifactStorageUri = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--artifact_storage_uri=')) {
      warnings.add(
        'WARNING: Deprecated option --artifact_storage_uri is used. Please use --artifact_service_uri instead.',
      );
      deprecatedArtifactStorageUri = arg.substring(
        '--artifact_storage_uri='.length,
      );
      continue;
    }
    if (arg == '--use_local_storage') {
      explicitUseLocalStorage = true;
      continue;
    }
    if (arg == '--no_use_local_storage' || arg == '--no-use_local_storage') {
      explicitUseLocalStorage = false;
      continue;
    }
    if (arg == '--trigger_sources' || arg == '--trigger-sources') {
      triggerSources = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--trigger_sources=')) {
      triggerSources = arg.substring('--trigger_sources='.length);
      continue;
    }
    if (arg.startsWith('--trigger-sources=')) {
      triggerSources = arg.substring('--trigger-sources='.length);
      continue;
    }
    if (arg == '--trigger_oidc_audience' || arg == '--trigger-oidc-audience') {
      triggerOidcAudience = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--trigger_oidc_audience=')) {
      triggerOidcAudience = arg.substring('--trigger_oidc_audience='.length);
      continue;
    }
    if (arg.startsWith('--trigger-oidc-audience=')) {
      triggerOidcAudience = arg.substring('--trigger-oidc-audience='.length);
      continue;
    }
    if (arg == '--trigger_oidc_service_accounts' ||
        arg == '--trigger-oidc-service-accounts') {
      triggerOidcServiceAccounts = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--trigger_oidc_service_accounts=')) {
      triggerOidcServiceAccounts = arg.substring(
        '--trigger_oidc_service_accounts='.length,
      );
      continue;
    }
    if (arg.startsWith('--trigger-oidc-service-accounts=')) {
      triggerOidcServiceAccounts = arg.substring(
        '--trigger-oidc-service-accounts='.length,
      );
      continue;
    }
    if (arg == '--with_cloud_run_sandbox' || arg == '--with-cloud-run-sandbox') {
      withCloudRunSandbox = true;
      continue;
    }
    if (arg == '--extra_packages' || arg == '--extra-packages') {
      extraPackages.add(_nextArg(args, i, arg));
      i += 1;
      continue;
    }
    if (arg.startsWith('--extra_packages=')) {
      extraPackages.add(arg.substring('--extra_packages='.length));
      continue;
    }
    if (arg.startsWith('--extra-packages=')) {
      extraPackages.add(arg.substring('--extra-packages='.length));
      continue;
    }
    if (arg == '-a' || arg == '--provider-args' || arg == '--provider_args') {
      final String value = _nextArg(args, i, arg).trim();
      if (value.isEmpty) {
        throw ArgumentError('Invalid value for $arg: cannot be empty.');
      }
      providerArgs.add(value);
      i += 1;
      continue;
    }
    if (arg.startsWith('--provider-args=')) {
      final String value = arg.substring('--provider-args='.length).trim();
      if (value.isEmpty) {
        throw ArgumentError('Invalid value for --provider-args: cannot be empty.');
      }
      providerArgs.add(value);
      continue;
    }
    if (arg.startsWith('--provider_args=')) {
      final String value = arg.substring('--provider_args='.length).trim();
      if (value.isEmpty) {
        throw ArgumentError('Invalid value for --provider_args: cannot be empty.');
      }
      providerArgs.add(value);
      continue;
    }
    if (arg == '-e' || arg == '--env') {
      envVars.add(_validateKeyValueOption(_nextArg(args, i, arg), arg));
      i += 1;
      continue;
    }
    if (arg.startsWith('--env=')) {
      envVars.add(
        _validateKeyValueOption(arg.substring('--env='.length), '--env'),
      );
      continue;
    }
    if (arg == '--api_key' || arg == '--api-key') {
      apiKey = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--api_key=')) {
      apiKey = arg.substring('--api_key='.length);
      continue;
    }
    if (arg.startsWith('--api-key=')) {
      apiKey = arg.substring('--api-key='.length);
      continue;
    }
    if (arg == '--staging_bucket' ||
        arg == '--adk_app' ||
        arg == '--adk_app_object' ||
        arg == '--env_file' ||
        arg == '--requirements_file') {
      warnings.add(
        'WARNING: Deprecated option $arg is used and will be removed in the future.',
      );
      _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--staging_bucket=') ||
        arg.startsWith('--adk_app=') ||
        arg.startsWith('--adk_app_object=') ||
        arg.startsWith('--env_file=') ||
        arg.startsWith('--requirements_file=')) {
      final String flagName = arg.substring(0, arg.indexOf('='));
      warnings.add(
        'WARNING: Deprecated option $flagName is used and will be removed in the future.',
      );
      continue;
    }
    if (arg == '--absolutize_imports' ||
        arg.startsWith('--absolutize_imports=')) {
      warnings.add(
        'WARNING: Deprecated option --absolutize_imports is used and will be removed in the future.',
      );
      if (arg == '--absolutize_imports' &&
          i + 1 < args.length &&
          (args[i + 1] == 'true' || args[i + 1] == 'false')) {
        i += 1;
      }
      continue;
    }
    if (arg == '--agent_engine_id' || arg == '--agent-engine-id') {
      agentEngineId = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--agent_engine_id=')) {
      agentEngineId = arg.substring('--agent_engine_id='.length);
      continue;
    }
    if (arg.startsWith('--agent-engine-id=')) {
      agentEngineId = arg.substring('--agent-engine-id='.length);
      continue;
    }
    if (arg == '--update_if_exists' || arg == '--update-if-exists') {
      updateIfExists = true;
      continue;
    }
    if (arg == '--display_name' || arg == '--display-name') {
      displayName = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--display_name=')) {
      displayName = arg.substring('--display_name='.length);
      continue;
    }
    if (arg.startsWith('--display-name=')) {
      displayName = arg.substring('--display-name='.length);
      continue;
    }
    if (arg == '--description') {
      description = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--description=')) {
      description = arg.substring('--description='.length);
      continue;
    }
    if (arg == '--agent_engine_config_file' ||
        arg == '--agent-engine-config-file') {
      agentEngineConfigFile = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--agent_engine_config_file=')) {
      agentEngineConfigFile = arg.substring(
        '--agent_engine_config_file='.length,
      );
      continue;
    }
    if (arg.startsWith('--agent-engine-config-file=')) {
      agentEngineConfigFile = arg.substring(
        '--agent-engine-config-file='.length,
      );
      continue;
    }
    if (arg == '--validate-agent-import') {
      explicitValidateAgentImport = true;
      continue;
    }
    if (arg == '--no-validate-agent-import') {
      explicitValidateAgentImport = false;
      continue;
    }
    if (arg == '--skip-agent-import-validation') {
      skipAgentImportValidation = true;
      continue;
    }
    if (arg == '--worker_pool' || arg == '--worker-pool') {
      workerPool = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--worker_pool=')) {
      workerPool = arg.substring('--worker_pool='.length);
      continue;
    }
    if (arg.startsWith('--worker-pool=')) {
      workerPool = arg.substring('--worker-pool='.length);
      continue;
    }
    if (arg == '--cluster_name' || arg == '--cluster-name') {
      clusterName = _nextArg(args, i, arg);
      i += 1;
      continue;
    }
    if (arg.startsWith('--cluster_name=')) {
      clusterName = arg.substring('--cluster_name='.length);
      continue;
    }
    if (arg.startsWith('--cluster-name=')) {
      clusterName = arg.substring('--cluster-name='.length);
      continue;
    }
    if (arg == '--service_type' || arg == '--service-type') {
      serviceType = _validateGkeServiceType(_nextArg(args, i, arg));
      i += 1;
      continue;
    }
    if (arg.startsWith('--service_type=')) {
      serviceType = _validateGkeServiceType(
        arg.substring('--service_type='.length),
      );
      continue;
    }
    if (arg.startsWith('--service-type=')) {
      serviceType = _validateGkeServiceType(
        arg.substring('--service-type='.length),
      );
      continue;
    }
    if (arg == '--dry-run') {
      dryRun = true;
      continue;
    }

    if (!arg.startsWith('-') &&
        !targetExplicitlySet &&
        !positionalTargetConsumed) {
      try {
        _parseDeployTarget(arg);
        targetRaw = arg;
        positionalTargetConsumed = true;
        continue;
      } on ArgumentError {
        // Not a target name; treat as agent folder or extra arg.
      }
    }
    if (!arg.startsWith('-') && agentFolder == null) {
      agentFolder = arg;
      continue;
    }
    extraArgs.add(arg);
  }

  if (agentEngineId != null &&
      agentEngineId.trim().isNotEmpty &&
      updateIfExists) {
    throw ArgumentError(
      'Do not pass both --agent_engine_id and --update_if_exists.',
    );
  }

  if (explicitValidateAgentImport == true && skipAgentImportValidation) {
    throw ArgumentError(
      'Do not pass both --validate-agent-import and --skip-agent-import-validation.',
    );
  }
  final bool resolvedValidateAgentImport =
      !skipAgentImportValidation && (explicitValidateAgentImport ?? true);

  sessionServiceUri ??= deprecatedSessionDbUrl;
  artifactServiceUri ??= deprecatedArtifactStorageUri;

  if (explicitUseLocalStorage != null &&
      ((sessionServiceUri != null && sessionServiceUri.trim().isNotEmpty) ||
          (artifactServiceUri != null &&
              artifactServiceUri.trim().isNotEmpty))) {
    throw ArgumentError(
      'Cannot specify both --use_local_storage/--no_use_local_storage and --session_service_uri or --artifact_service_uri.',
    );
  }

  if (withUi) {
    warnings.add(
      'WARNING: --with_ui is enabled. The ADK web UI is for development and testing only — do not use in production.',
    );
  }

  validateExtraPackages(extraPackages);

  final DeployTarget resolvedTarget = _parseDeployTarget(targetRaw);
  final String resolvedProject =
      resolvedTarget == DeployTarget.docker ||
          (resolvedTarget == DeployTarget.agentEngine &&
              apiKey != null &&
              apiKey.trim().isNotEmpty)
      ? (project?.trim().isNotEmpty == true
            ? project!.trim()
            : (env['GOOGLE_CLOUD_PROJECT']?.trim() ?? ''))
      : resolveProject(project, env: env);
  final String resolvedService =
      (clusterName != null &&
          clusterName.trim().isNotEmpty &&
          resolvedTarget == DeployTarget.gke &&
          service == 'adk-default-service-name')
      ? clusterName.trim()
      : (service.trim().isEmpty
            ? 'adk-default-service-name'
            : service.trim());
  final String resolvedRegion = region.trim().isEmpty
      ? 'us-central1'
      : region.trim();
  final String resolvedImage = image == null || image.trim().isEmpty
      ? (resolvedProject.isEmpty
            ? 'adk-service:latest'
            : 'gcr.io/$resolvedProject/adk-service:latest')
      : image.trim();
  final String? resolvedServiceAccount =
      serviceAccount == null || serviceAccount.trim().isEmpty
      ? null
      : serviceAccount.trim();
  validateServiceAccountEmail(resolvedServiceAccount);

  final bool defaultUseLocalStorage = resolvedTarget == DeployTarget.docker;
  final String? resolvedPythonVersion =
      pythonVersion ??
      (resolvedTarget == DeployTarget.agentEngine
          ? null
          : defaultPythonVersion);

  return DeployCliOptions(
    target: resolvedTarget,
    service: resolvedService,
    project: resolvedProject,
    region: resolvedRegion,
    image: resolvedImage,
    serviceAccount: resolvedServiceAccount,
    agentFolder: agentFolder,
    appName: appName,
    tempFolder: tempFolder,
    port: port,
    traceToCloud: traceToCloud,
    otelToCloud: otelToCloud,
    withUi: withUi,
    adkVersion: adkVersion,
    pythonVersion: resolvedPythonVersion,
    logLevel: logLevel,
    allowOrigins: allowOrigins,
    sessionServiceUri: sessionServiceUri,
    artifactServiceUri: artifactServiceUri,
    memoryServiceUri: memoryServiceUri,
    useLocalStorage: explicitUseLocalStorage ?? defaultUseLocalStorage,
    a2a: a2a,
    triggerSources: triggerSources,
    triggerOidcAudience: triggerOidcAudience,
    triggerOidcServiceAccounts: triggerOidcServiceAccounts,
    withCloudRunSandbox: withCloudRunSandbox,
    extraPackages: extraPackages,
    providerArgs: providerArgs,
    envVars: envVars,
    apiKey: apiKey,
    agentEngineId: agentEngineId,
    updateIfExists: updateIfExists,
    displayName: displayName,
    description: description,
    agentEngineConfigFile: agentEngineConfigFile,
    workerPool: workerPool,
    clusterName: clusterName,
    serviceType: serviceType,
    validateAgentImport: resolvedValidateAgentImport,
    warnings: warnings,
    extraArgs: extraArgs,
    dryRun: dryRun,
  );
}

String _validateDeployLogLevel(String raw) {
  final String upper = raw.trim().toUpperCase();
  const Set<String> allowed = <String>{
    'DEBUG',
    'INFO',
    'WARNING',
    'ERROR',
    'CRITICAL',
  };
  if (!allowed.contains(upper)) {
    throw ArgumentError(
      'Invalid log level: $raw. Allowed values: DEBUG, INFO, WARNING, ERROR, CRITICAL.',
    );
  }
  return upper;
}

String _validateGkeServiceType(String raw) {
  final String trimmed = raw.trim();
  if (trimmed != 'ClusterIP' && trimmed != 'LoadBalancer') {
    throw ArgumentError(
      "Invalid value for '--service_type': '$raw' is not one of 'ClusterIP', 'LoadBalancer'.",
    );
  }
  return trimmed;
}

String _validateKeyValueOption(String raw, String option) {
  if (!raw.contains('=')) {
    throw ArgumentError(
      "Invalid value for '$option': '$raw' must be in KEY=VALUE format.",
    );
  }
  final String key = raw.substring(0, raw.indexOf('=')).trim();
  if (key.isEmpty) {
    throw ArgumentError(
      "Invalid value for '$option': '$raw' must have a non-empty KEY.",
    );
  }
  return raw;
}

String _nextArg(List<String> args, int index, String option) {
  if (index + 1 >= args.length) {
    throw ArgumentError('Missing value for $option.');
  }
  return args[index + 1];
}

DeployTarget _parseDeployTarget(String value) {
  final String normalized = value.trim().toLowerCase();
  switch (normalized) {
    case 'cloud_run':
    case 'cloud-run':
    case 'cloudrun':
      return DeployTarget.cloudRun;
    case 'docker':
      return DeployTarget.docker;
    case 'agent_engine':
    case 'agent-engine':
    case 'agentengine':
      return DeployTarget.agentEngine;
    case 'gke':
      return DeployTarget.gke;
    default:
      throw ArgumentError(
        'Unknown deploy target: $value. '
        'Allowed values: cloud_run, docker, agent_engine, gke.',
      );
  }
}

/// Executes a deployment subprocess and pipes stdout and stderr to the provided sinks.
Future<int> defaultDeployRunner(
  List<String> command, {
  required IOSink out,
  required IOSink err,
  required Map<String, String> environment,
}) async {
  final Process process = await Process.start(
    command.first,
    command.skip(1).toList(growable: false),
    runInShell: Platform.isWindows,
    environment: environment,
  );

  final Future<void> stdoutPump = process.stdout
      .transform(systemEncoding.decoder)
      .forEach(out.write);
  final Future<void> stderrPump = process.stderr
      .transform(systemEncoding.decoder)
      .forEach(err.write);

  final int exitCode = await process.exitCode;
  await stdoutPump;
  await stderrPump;
  return exitCode;
}

/// The resolved Google Cloud project ID for deployment.
///
/// [projectInOption] takes precedence over `GOOGLE_CLOUD_PROJECT`.
/// Throws a [StateError] when neither source provides a value.
String resolveProject(String? projectInOption, {Map<String, String>? env}) {
  final String? fromOption = projectInOption?.trim();
  if (fromOption != null && fromOption.isNotEmpty) {
    return fromOption;
  }
  final String? fromEnv = (env ?? Platform.environment)['GOOGLE_CLOUD_PROJECT']
      ?.trim();
  if (fromEnv == null || fromEnv.isEmpty) {
    throw StateError('GOOGLE_CLOUD_PROJECT is not set.');
  }
  return fromEnv;
}

/// Validates raw `gcloud` passthrough [args].
///
/// Throws an [ArgumentError] when an argument contains newline characters.
void validateGcloudExtraArgs(List<String> args) {
  for (final String arg in args) {
    if (arg.contains('\n') || arg.contains('\r')) {
      throw ArgumentError('Invalid gcloud extra arg: $arg');
    }
  }
}

/// The `gcloud run deploy` command built from [command].
List<String> toCloudRun(DeployCommand command) {
  validateGcloudExtraArgs(command.extraArgs);
  validateServiceAccountEmail(command.serviceAccount);
  validateExtraPackages(command.extraPackages);
  if (command.pythonVersion != null) {
    validatePythonVersion(command.pythonVersion!);
  }
  return <String>[
    'gcloud',
    if (command.withCloudRunSandbox) 'beta',
    'run',
    'deploy',
    command.service,
    '--project',
    command.project,
    '--region',
    command.region,
    '--port',
    '${command.port}',
    if (command.tempFolder != null && command.tempFolder!.isNotEmpty) ...<String>[
      '--source',
      command.tempFolder!,
    ] else ...<String>[
      '--image',
      command.image,
    ],
    if (command.serviceAccount != null) ...<String>[
      '--service-account',
      command.serviceAccount!,
    ],
    if (command.withCloudRunSandbox) '--sandbox-launcher',
    '--verbosity',
    command.logLevel.toLowerCase(),
    if (command.envVars.isNotEmpty) ...<String>[
      '--update-env-vars',
      command.envVars.join(','),
    ],
    '--labels',
    'created-by=adk',
    ...command.providerArgs,
    ...command.extraArgs,
  ];
}

/// The `docker run` command built from [command].
List<String> toDocker(DeployCommand command) {
  validateGcloudExtraArgs(command.extraArgs);
  if (command.pythonVersion != null) {
    validatePythonVersion(command.pythonVersion!);
  }
  return <String>[
    'docker',
    'run',
    '--rm',
    '-p',
    '${command.port}:${command.port}',
    '--name',
    command.service,
    for (final String envVar in command.envVars) ...<String>['-e', envVar],
    command.image,
    ...command.extraArgs,
  ];
}

/// Resolves the Agent Engine configuration dictionary for [agentFolder],
/// applying `--display_name` and `--description` overrides while preserving
/// non-empty `display_name` values from `.agent_engine_config.json` before
/// falling back to the agent folder basename (`app_name`).
Map<String, Object?> resolveAgentEngineConfig({
  required String agentFolder,
  String agentEngineConfigFile = '',
  String displayName = '',
  String description = '',
  String? appName,
  IOSink? out,
}) {
  final Directory agentDir = Directory(agentFolder).absolute;
  final String parentFolder = agentDir.parent.path;
  final String resolvedAppName = (appName != null && appName.trim().isNotEmpty)
      ? appName.trim()
      : agentDir.uri.pathSegments
            .where((String segment) => segment.isNotEmpty)
            .last;

  String configPath = agentEngineConfigFile.trim();
  if (configPath.isNotEmpty && !File(configPath).existsSync()) {
    throw FileSystemException(
      'Agent Platform config file not found: $parentFolder/$configPath',
      configPath,
    );
  }
  if (configPath.isEmpty) {
    configPath =
        '${agentDir.path}${Platform.pathSeparator}.agent_engine_config.json';
  }

  final Map<String, Object?> agentConfig = <String, Object?>{};
  final File configFile = File(configPath);
  if (configFile.existsSync()) {
    out?.writeln('Reading agent platform config from $configPath');
    final Object? decoded = jsonDecode(configFile.readAsStringSync());
    if (decoded is Map) {
      agentConfig.addAll(
        decoded.map((Object? key, Object? value) => MapEntry('$key', value)),
      );
    }
  }

  if (displayName.isNotEmpty) {
    if (agentConfig.containsKey('display_name')) {
      out?.writeln(
        'Overriding display_name in agent platform config with $displayName',
      );
    }
    agentConfig['display_name'] = displayName;
  } else {
    final Object? existingDisplayName = agentConfig['display_name'];
    if (existingDisplayName is! String || existingDisplayName.isEmpty) {
      agentConfig['display_name'] = resolvedAppName;
    }
  }

  if (description.isNotEmpty) {
    if (agentConfig.containsKey('description')) {
      out?.writeln(
        'Overriding description in agent platform config with $description',
      );
    }
    agentConfig['description'] = description;
  }

  return agentConfig;
}

/// Exception raised when Agent Engine deployment resolution or lookup fails.
class AgentEngineDeployException implements Exception {
  /// Creates an [AgentEngineDeployException] with [message] and optional [cause].
  const AgentEngineDeployException(this.message, {this.cause});

  /// Human-readable error message.
  final String message;

  /// Optional underlying cause.
  final Object? cause;

  @override
  String toString() => message;
}

/// Metadata describing an existing or newly created Agent Engine runtime.
class AgentEngineRuntimeInfo {
  /// Creates an [AgentEngineRuntimeInfo] entry.
  const AgentEngineRuntimeInfo({
    required this.name,
    this.displayName,
    this.updateTime,
  });

  /// Full resource name of the Agent Engine runtime.
  final String name;

  /// Optional display name of the Agent Engine runtime.
  final String? displayName;

  /// Optional last update timestamp string.
  final String? updateTime;
}

/// Client interface for Vertex AI Agent Engine runtime lifecycle operations.
abstract class AgentEngineRuntimesClient {
  /// Lists Agent Runtimes matching an optional AIP-160 [filter] expression.
  Future<List<AgentEngineRuntimeInfo>> list({String? filter});

  /// Creates a new empty Agent Runtime instance.
  Future<AgentEngineRuntimeInfo> create();

  /// Updates an existing Agent Runtime identified by [name] with [config].
  Future<void> update({
    required String name,
    required Map<String, Object?> config,
  });

  /// Deletes an Agent Runtime identified by [name].
  Future<void> delete({required String name});
}

/// Formats an [AgentEngineRuntimeInfo] entry for CLI warnings and errors.
String formatAgentEngineRuntime(AgentEngineRuntimeInfo runtime) {
  final String updateTime =
      (runtime.updateTime == null || runtime.updateTime!.isEmpty)
      ? '?'
      : runtime.updateTime!;
  return '  ${runtime.name}  (updated $updateTime)';
}

/// Looks up existing Agent Runtimes with [displayName].
///
/// When [raiseOnError] is `false`, errors or an empty [displayName] degrade to
/// an empty list so default creates are not blocked. When `true`, they throw
/// [AgentEngineDeployException] so `--update_if_exists` never silently creates
/// a duplicate instead of updating.
Future<List<AgentEngineRuntimeInfo>> findAgentEngineRuntimesByDisplayName(
  AgentEngineRuntimesClient client,
  String? displayName, {
  bool raiseOnError = false,
}) async {
  if (displayName == null || displayName.isEmpty) {
    if (raiseOnError) {
      throw const AgentEngineDeployException(
        'Cannot resolve existing Agent Runtimes for --update_if_exists '
        'without a non-empty display name.',
      );
    }
    return const <AgentEngineRuntimeInfo>[];
  }
  final String escaped = displayName
      .replaceAll(r'\', r'\\')
      .replaceAll('"', r'\"');
  try {
    return await client.list(filter: 'display_name="$escaped"');
  } on Object catch (error) {
    if (raiseOnError) {
      throw AgentEngineDeployException(
        'Failed to look up existing Agent Runtimes with display name '
        '"$displayName" for --update_if_exists: $error',
        cause: error,
      );
    }
    return const <AgentEngineRuntimeInfo>[];
  }
}

Map<String, Object?> _deployedEnvVars(Map<String, Object?> agentConfig) {
  final Object? raw = agentConfig['env_vars'];
  if (raw == null) {
    final Map<String, Object?> created = <String, Object?>{};
    agentConfig['env_vars'] = created;
    return created;
  }
  if (raw is Map) {
    final Map<String, Object?> map = raw is Map<String, Object?>
        ? raw
        : raw.map((Object? k, Object? v) => MapEntry<String, Object?>('$k', v));
    agentConfig['env_vars'] = map;
    return map;
  }
  throw const AgentEngineDeployException(
    'env_vars in agent platform config must be a JSON object.',
  );
}

/// Deploys an agent to Vertex AI Agent Engine using [client].
///
/// Handles duplicate display-name warnings, `--update_if_exists` resolution,
/// Express Mode validation, resource name normalization, and cleanup of newly
/// created runtimes on update failure (while preserving pre-existing runtimes).
Future<String> deployToAgentEngine({
  required AgentEngineRuntimesClient client,
  String? agentFolder,
  String? project,
  String? region,
  String? appName,
  String? agentEngineId,
  String displayName = '',
  String description = '',
  String agentEngineConfigFile = '',
  bool updateIfExists = false,
  String? adkVersion,
  String? pythonVersion,
  bool validateAgentImport = true,
  bool otelToCloud = false,
  String? apiKey,
  Map<String, String>? envVars,
  IOSink? out,
  IOSink? err,
  Future<void> Function(String resourceName, Map<String, Object?> agentConfig)?
  onPrepareDeployment,
}) async {
  final String? normalizedAgentEngineId =
      (agentEngineId != null && agentEngineId.trim().isNotEmpty)
      ? agentEngineId.trim()
      : null;
  if (normalizedAgentEngineId != null && updateIfExists) {
    throw ArgumentError(
      'Do not pass both --agent_engine_id and --update_if_exists.',
    );
  }
  if (pythonVersion != null) {
    validatePythonVersion(pythonVersion);
  }

  final Map<String, Object?> agentConfig =
      (agentFolder != null && agentFolder.trim().isNotEmpty) ||
          agentEngineConfigFile.trim().isNotEmpty
      ? resolveAgentEngineConfig(
          agentFolder: agentFolder ?? '.',
          agentEngineConfigFile: agentEngineConfigFile,
          displayName: displayName,
          description: description,
          appName: appName,
          out: out,
        )
      : <String, Object?>{
          if (displayName.isNotEmpty) 'display_name': displayName,
          if (description.isNotEmpty) 'description': description,
        };
  resolvePythonVersionFromAgentConfig(agentConfig, pythonVersion, out: out);
  resolveAgentEngineValidateAgentImport(
    validateAgentImport: validateAgentImport,
    adkVersion: adkVersion,
    out: out,
    err: err,
  );
  if (envVars != null && envVars.isNotEmpty) {
    if (agentConfig.containsKey('env_vars')) {
      final List<String> sortedKeys = envVars.keys.toList()..sort();
      out?.writeln(
        'Overriding env_vars in agent platform config with $sortedKeys',
      );
    }
    agentConfig['env_vars'] = Map<String, String>.from(envVars);
  }
  if (!agentConfig.containsKey('env_vars')) {
    agentConfig['env_vars'] = envVars != null && envVars.isNotEmpty
        ? Map<String, String>.from(envVars)
        : null;
  }
  String? effectiveApiKey =
      (apiKey != null && apiKey.trim().isNotEmpty) ? apiKey.trim() : null;
  if (effectiveApiKey != null) {
    final Map<String, Object?> deployedEnvVars = _deployedEnvVars(agentConfig);
    if (envVars != null && envVars.containsKey('GOOGLE_API_KEY')) {
      out?.writeln(
        'Ignoring GOOGLE_API_KEY in .env as `--api_key` was explicitly passed '
        'and takes precedence',
      );
    } else if (deployedEnvVars.containsKey('GOOGLE_API_KEY')) {
      out?.writeln(
        'Ignoring GOOGLE_API_KEY in agent platform config env_vars as '
        '`--api_key` was explicitly passed and takes precedence',
      );
    }
    deployedEnvVars['GOOGLE_GENAI_USE_ENTERPRISE'] = '1';
    deployedEnvVars['GOOGLE_API_KEY'] = effectiveApiKey;
  } else if ((project == null || project.trim().isEmpty) &&
      envVars != null &&
      envVars.containsKey('GOOGLE_API_KEY')) {
    effectiveApiKey = envVars['GOOGLE_API_KEY'];
    out?.writeln('api_key set by GOOGLE_API_KEY in env_vars');
  }
  if (otelToCloud) {
    final Map<String, Object?> deployedEnvVars = _deployedEnvVars(agentConfig);
    if (deployedEnvVars.containsKey('GOOGLE_CLOUD_AGENT_ENGINE_ENABLE_TELEMETRY')) {
      out?.writeln(
        'Ignoring GOOGLE_CLOUD_AGENT_ENGINE_ENABLE_TELEMETRY in env_vars '
        'as `--otel_to_cloud` was explicitly passed and takes precedence',
      );
    }
    deployedEnvVars['GOOGLE_CLOUD_AGENT_ENGINE_ENABLE_TELEMETRY'] = 'true';
    if (!deployedEnvVars.containsKey('ADK_CAPTURE_MESSAGE_CONTENT_IN_SPANS')) {
      deployedEnvVars['ADK_CAPTURE_MESSAGE_CONTENT_IN_SPANS'] = 'false';
    }
  } else if (envVars != null) {
    final String? enableTelemetry =
        envVars['GOOGLE_CLOUD_AGENT_ENGINE_ENABLE_TELEMETRY']?.toLowerCase();
    if (enableTelemetry == 'true' || enableTelemetry == '1') {
      out?.writeln('`--otel_to_cloud` is set to True by env_vars');
    }
  }
  agentConfig['agent_framework'] = 'google-adk';

  final String? normalizedProject =
      (project != null && project.trim().isNotEmpty) ? project.trim() : null;
  final String? normalizedRegion = (region != null && region.trim().isNotEmpty)
      ? region.trim()
      : null;
  final bool hasProjectAndRegion =
      normalizedProject != null && normalizedRegion != null;

  String? resourceName = normalizedAgentEngineId;
  bool createdHere = false;

  if (resourceName == null) {
    if (updateIfExists && !hasProjectAndRegion) {
      throw const AgentEngineDeployException(
        '--update_if_exists requires a Google Cloud project and region '
        '(not supported in Express Mode); replace --update_if_exists with '
        '--agent_engine_id, or pass --project and --region.',
      );
    }
    final Object? configDisplayName = agentConfig['display_name'];
    final String? resolvedDisplayName =
        (configDisplayName is String && configDisplayName.isNotEmpty)
        ? configDisplayName
        : (displayName.isNotEmpty ? displayName : null);

    final List<AgentEngineRuntimeInfo> matches = hasProjectAndRegion
        ? await findAgentEngineRuntimesByDisplayName(
            client,
            resolvedDisplayName,
            raiseOnError: updateIfExists,
          )
        : const <AgentEngineRuntimeInfo>[];

    if (updateIfExists && matches.length == 1) {
      resourceName = matches.first.name;
      out?.writeln(
        'Updating existing instance with display name '
        '"$resolvedDisplayName": $resourceName',
      );
    } else if (updateIfExists && matches.length > 1) {
      final String candidates = matches
          .map(formatAgentEngineRuntime)
          .join('\n');
      throw AgentEngineDeployException(
        '${matches.length} Agent Runtimes have display name '
        '"$resolvedDisplayName"; replace --update_if_exists with '
        '--agent_engine_id to pick one:\n$candidates',
      );
    } else {
      if (matches.isNotEmpty) {
        err?.writeln(
          _formatDuplicateDisplayNameWarning(
            matches: matches,
            displayName: resolvedDisplayName ?? '',
            project: normalizedProject!,
            region: normalizedRegion!,
          ),
        );
      }
      final AgentEngineRuntimeInfo runtime = await client.create();
      resourceName = runtime.name;
      createdHere = true;
      out?.writeln('Created a new instance: $resourceName');
    }
  } else if (hasProjectAndRegion && !resourceName.startsWith('projects/')) {
    resourceName =
        'projects/$normalizedProject/locations/$normalizedRegion/reasoningEngines/$resourceName';
  }

  if (onPrepareDeployment != null) {
    await onPrepareDeployment(resourceName, agentConfig);
  }

  try {
    await client.update(name: resourceName, config: agentConfig);
  } on Object catch (error) {
    err?.writeln('Failed to deploy to Agent Platform: $error');
    // Only delete the instance if it was newly created in this function.
    if (createdHere) {
      await client.delete(name: resourceName);
      out?.writeln('Cleaned up the instance: $resourceName');
    }
    rethrow;
  }

  return resourceName;
}

Map<String, String>? _parseDeployEnvVars(List<String> entries) {
  if (entries.isEmpty) {
    return null;
  }
  final Map<String, String> parsed = <String, String>{};
  for (final String entry in entries) {
    final int eqIdx = entry.indexOf('=');
    if (eqIdx <= 0) {
      throw ArgumentError(
        'Invalid env var "$entry": expected KEY=VALUE format.',
      );
    }
    parsed[entry.substring(0, eqIdx).trim()] = entry.substring(eqIdx + 1);
  }
  return parsed;
}

/// The `adk deploy agent_engine` command preview from [command].
List<String> toAgentEngine(
  DeployCommand command, {
  IOSink? out,
  IOSink? err,
}) {
  if (command.agentEngineId != null &&
      command.agentEngineId!.trim().isNotEmpty &&
      command.updateIfExists) {
    throw ArgumentError(
      'Do not pass both --agent_engine_id and --update_if_exists.',
    );
  }
  validateGcloudExtraArgs(command.extraArgs);
  validateServiceAccountEmail(command.serviceAccount);
  validateExtraPackages(command.extraPackages);
  if (command.pythonVersion != null) {
    validatePythonVersion(command.pythonVersion!);
  }
  resolveAgentEngineValidateAgentImport(
    validateAgentImport: command.validateAgentImport,
    adkVersion: command.adkVersion,
    out: out,
    err: err,
  );
  String? resolvedDisplayName;
  if (command.agentFolder != null && command.agentFolder!.trim().isNotEmpty ||
      command.agentEngineConfigFile.trim().isNotEmpty) {
    final Map<String, Object?> agentConfig = resolveAgentEngineConfig(
      agentFolder: command.agentFolder ?? '.',
      agentEngineConfigFile: command.agentEngineConfigFile,
      displayName: command.displayName,
      description: command.description,
      appName: command.appName,
      out: out,
    );
    resolvePythonVersionFromAgentConfig(
      agentConfig,
      command.pythonVersion,
      out: out,
    );
    final Object? candidate = agentConfig['display_name'];
    if (candidate is String && candidate.isNotEmpty) {
      resolvedDisplayName = candidate;
    }
  } else if (command.displayName.isNotEmpty) {
    resolvedDisplayName = command.displayName;
  }
  return <String>[
    'adk',
    'deploy',
    'agent_engine',
    if (command.project.isNotEmpty) ...<String>['--project', command.project],
    if (command.region.isNotEmpty) ...<String>['--region', command.region],
    if (resolvedDisplayName != null && resolvedDisplayName.isNotEmpty) ...<String>[
      '--display_name',
      resolvedDisplayName,
    ],
    if (command.agentEngineId != null &&
        command.agentEngineId!.isNotEmpty) ...<String>[
      '--agent_engine_id',
      command.agentEngineId!,
    ],
    if (command.updateIfExists) '--update_if_exists',
    if (command.otelToCloud) '--otel_to_cloud',
    if (command.serviceAccount != null) ...<String>[
      '--service_account',
      command.serviceAccount!,
    ],
    if (command.workerPool != null && command.workerPool!.isNotEmpty) ...<String>[
      '--worker_pool',
      command.workerPool!,
    ],
    if (command.agentFolder != null && command.agentFolder!.isNotEmpty)
      command.agentFolder!,
    ...command.extraArgs,
  ];
}

/// Returns the ordered GKE deployment commands (`gcloud builds submit`,
/// `gcloud container clusters get-credentials`, and `kubectl apply`).
List<List<String>> toGkePlan(DeployCommand command) {
  validateGcloudExtraArgs(command.extraArgs);
  validateExtraPackages(command.extraPackages);
  if (command.pythonVersion != null) {
    validatePythonVersion(command.pythonVersion!);
  }
  final String tempDir = (command.tempFolder != null &&
          command.tempFolder!.isNotEmpty)
      ? command.tempFolder!
      : '.';
  final String sep = Platform.pathSeparator;
  final String cluster = command.clusterName?.isNotEmpty == true
      ? command.clusterName!
      : command.service;
  return <List<String>>[
    <String>[
      'gcloud',
      'builds',
      'submit',
      '--tag',
      command.image,
      '--project',
      command.project,
      '--verbosity',
      command.logLevel.toLowerCase(),
      tempDir,
    ],
    <String>[
      'gcloud',
      'container',
      'clusters',
      'get-credentials',
      cluster,
      '--project',
      command.project,
      if (command.region.isNotEmpty) ...<String>['--region', command.region],
      ...command.extraArgs,
    ],
    <String>[
      'kubectl',
      'apply',
      '-f',
      '$tempDir${sep}deployment.yaml',
    ],
  ];
}

/// The `kubectl apply` command from [command] (after `gcloud builds submit`
/// and `gcloud container clusters get-credentials`).
List<String> toGke(DeployCommand command) {
  return toGkePlan(command).last;
}

Future<ProcessResult> _defaultProcessRunner(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
}) {
  return Process.run(
    executable,
    arguments,
    workingDirectory: workingDirectory,
  );
}

/// Stages agent source files, `agent_engine_app.py`, `requirements.txt`, and
/// `Dockerfile` into [tempFolder] for Agent Engine deployment.
Future<Directory> stageAgentEngineFiles(
  DeployCommand command, {
  String? tempFolder,
  String? resourceName,
  IOSink? out,
}) async {
  final String sourceDirPath = command.agentFolder ?? '.';
  final Directory srcDir = Directory(sourceDirPath);
  if (!srcDir.existsSync()) {
    throw ArgumentError.value(
      sourceDirPath,
      'agentFolder',
      'Agent folder does not exist.',
    );
  }
  final String sep = Platform.pathSeparator;
  final String resolvedAppName = validateAppName(
    (command.appName != null && command.appName!.trim().isNotEmpty)
        ? command.appName!.trim()
        : srcDir.absolute.uri.pathSegments
              .where((String s) => s.isNotEmpty)
              .last,
  );
  final Directory targetTempDir =
      (tempFolder != null && tempFolder.isNotEmpty)
      ? Directory(tempFolder)
      : Directory.systemTemp.createTempSync('adk_agent_engine_deploy_');
  targetTempDir.createSync(recursive: true);

  final Directory stagedAgentDir = Directory(
    '${targetTempDir.path}${sep}agents$sep$resolvedAppName',
  )..createSync(recursive: true);
  _copyAgentDirectorySync(srcDir, stagedAgentDir);

  final File requirementsFile = File(
    '${stagedAgentDir.path}${sep}requirements.txt',
  );
  final String effectiveAdkVersion = command.adkVersion ?? adkPackageVersion;
  if (!requirementsFile.existsSync()) {
    requirementsFile.writeAsStringSync(
      'google-cloud-aiplatform[adk,agent_engines]\n'
      'google-adk[a2a]==$effectiveAdkVersion\n',
    );
  } else {
    final String existing = requirementsFile.readAsStringSync();
    if (!existing.contains('google-cloud-aiplatform')) {
      requirementsFile.writeAsStringSync(
        '${existing.trimRight()}\ngoogle-cloud-aiplatform[adk,agent_engines]\n',
      );
    }
  }

  final File agentEngineAppFile = File(
    '${targetTempDir.path}${sep}agent_engine_app.py',
  );
  agentEngineAppFile.writeAsStringSync(
    'from vertexai.agent_engines import AdkApp\n'
    'from agents.$resolvedAppName.agent import root_agent\n\n'
    'adk_app = AdkApp(\n'
    '    agent=root_agent,\n'
    '    enable_tracing=${command.traceToCloud ? 'True' : 'False'},\n'
    ')\n',
  );

  if (command.extraPackages.isNotEmpty) {
    validateExtraPackages(command.extraPackages);
    stageExtraPackages(
      targetTempDir: targetTempDir,
      extraPackages: command.extraPackages,
    );
  }

  final String effectiveUri = resourceName != null && resourceName.isNotEmpty
      ? 'agentengine://$resourceName'
      : 'memory://';
  final List<String> cmdArgs = <String>[
    'adk',
    'api_server',
    '--port=8080',
    '--host=0.0.0.0',
    '--session_service_uri=${command.sessionServiceUri ?? effectiveUri}',
    if (command.artifactServiceUri != null)
      '--artifact_service_uri=${command.artifactServiceUri}',
    '--memory_service_uri=${command.memoryServiceUri ?? effectiveUri}',
    if (command.traceToCloud) '--trace_to_cloud',
    if (command.otelToCloud) '--otel_to_cloud',
    '--a2a',
    if (command.triggerSources != null && command.triggerSources!.isNotEmpty)
      '--trigger_sources=${command.triggerSources}',
    if (command.triggerOidcAudience != null &&
        command.triggerOidcAudience!.isNotEmpty)
      '--trigger_oidc_audience=${command.triggerOidcAudience}',
    if (command.triggerOidcServiceAccounts != null &&
        command.triggerOidcServiceAccounts!.isNotEmpty)
      '--trigger_oidc_service_accounts=${command.triggerOidcServiceAccounts}',
    '/app/agents',
  ];
  final ({bool hasRequirements, bool hasLocalDeps}) reqInfo =
      inspectRequirements(requirementsFile.path);
  final ({String pre, String post}) depLayers = agentDepsInstallLayers(
    resolvedAppName,
    hasRequirements: reqInfo.hasRequirements,
    hasLocalDeps: reqInfo.hasLocalDeps,
  );
  final String dockerfileContent = renderDockerfile(
    appName: resolvedAppName,
    port: 8080,
    cmdArgs: cmdArgs,
    pythonVersion: command.pythonVersion ?? defaultPythonVersion,
    adkVersion: effectiveAdkVersion,
    hasRequirementsTxt: reqInfo.hasRequirements,
    hasLocalDeps: reqInfo.hasLocalDeps,
    installAgentDepsPre: depLayers.pre,
    installAgentDepsPost: depLayers.post,
    validateAgentImport: command.validateAgentImport,
    traceToCloud: command.traceToCloud,
    otelToCloud: command.otelToCloud,
  );
  File('${targetTempDir.path}${sep}Dockerfile').writeAsStringSync(
    dockerfileContent,
  );
  out?.writeln('Staged Agent Engine files in ${targetTempDir.path}');
  return targetTempDir;
}

/// Executes the full Cloud Run deployment workflow via [CloudRunDeployer].
Future<void> executeCloudRunDeploy(
  DeployCommand command, {
  DeployProcessRunner? processRunner,
  IOSink? out,
  IOSink? err,
}) async {
  final CloudRunDeployer deployer = CloudRunDeployer(
    processRunner: processRunner,
  );
  await deployer.deploy(
    agentFolder: command.agentFolder ?? '.',
    project: command.project,
    region: command.region,
    serviceName: command.service,
    appName: command.appName,
    tempFolder: command.tempFolder,
    port: command.port,
    traceToCloud: command.traceToCloud,
    otelToCloud: command.otelToCloud,
    withUi: command.withUi,
    adkVersion: command.adkVersion,
    logLevel: command.logLevel,
    sessionServiceUri: command.sessionServiceUri,
    artifactServiceUri: command.artifactServiceUri,
    memoryServiceUri: command.memoryServiceUri,
    useLocalStorage: command.useLocalStorage,
    allowOrigins: command.allowOrigins,
    a2a: command.a2a,
    triggerSources: command.triggerSources,
    triggerOidcAudience: command.triggerOidcAudience,
    triggerOidcServiceAccounts: command.triggerOidcServiceAccounts,
    withCloudRunSandbox: command.withCloudRunSandbox,
    extraGcloudArgs: command.extraArgs,
    providerArgs: command.providerArgs,
    envVars: command.envVars,
    extraPackages: command.extraPackages,
    pythonVersion: command.pythonVersion ?? defaultPythonVersion,
    validateAgentImport: command.validateAgentImport,
  );
}

/// Executes the full local Docker build and run workflow via [DockerDeployer].
Future<void> executeDockerDeploy(
  DeployCommand command, {
  DeployProcessRunner? processRunner,
  IOSink? out,
  IOSink? err,
}) async {
  final DockerDeployer deployer = DockerDeployer(
    processRunner: processRunner,
  );
  await deployer.deploy(
    agentFolder: command.agentFolder ?? '.',
    project: command.project,
    region: command.region,
    serviceName: command.service,
    appName: command.appName,
    tempFolder: command.tempFolder,
    port: command.port,
    traceToCloud: command.traceToCloud,
    otelToCloud: command.otelToCloud,
    withUi: command.withUi,
    adkVersion: command.adkVersion,
    logLevel: command.logLevel,
    sessionServiceUri: command.sessionServiceUri,
    artifactServiceUri: command.artifactServiceUri,
    memoryServiceUri: command.memoryServiceUri,
    useLocalStorage: command.useLocalStorage,
    allowOrigins: command.allowOrigins,
    a2a: command.a2a,
    triggerSources: command.triggerSources,
    triggerOidcAudience: command.triggerOidcAudience,
    triggerOidcServiceAccounts: command.triggerOidcServiceAccounts,
    extraPackages: command.extraPackages,
    envVars: command.envVars,
    providerArgs: command.providerArgs,
    pythonVersion: command.pythonVersion ?? defaultPythonVersion,
    buildImage: true,
    validateAgentImport: command.validateAgentImport,
  );
}

/// Executes the Agent Engine staging and deployment workflow.
Future<String?> executeAgentEngineDeploy(
  DeployCommand command, {
  AgentEngineRuntimesClient? client,
  DeployProcessRunner? processRunner,
  IOSink? out,
  IOSink? err,
}) async {
  final bool createdTemp =
      command.tempFolder == null || command.tempFolder!.isEmpty;
  final Directory stagedDir = await stageAgentEngineFiles(
    command,
    tempFolder: command.tempFolder,
    resourceName: command.agentEngineId,
    out: out,
  );
  try {
    if (client != null) {
      return await deployToAgentEngine(
        client: client,
        agentFolder: command.agentFolder,
        project: command.project,
        region: command.region,
        appName: command.appName,
        agentEngineId: command.agentEngineId,
        displayName: command.displayName,
        description: command.description,
        agentEngineConfigFile: command.agentEngineConfigFile,
        updateIfExists: command.updateIfExists,
        adkVersion: command.adkVersion,
        pythonVersion: command.pythonVersion,
        validateAgentImport: command.validateAgentImport,
        otelToCloud: command.otelToCloud,
        apiKey: command.apiKey,
        envVars: _parseDeployEnvVars(command.envVars),
        out: out,
        err: err,
      );
    }
    return null;
  } finally {
    if (createdTemp && stagedDir.existsSync()) {
      try {
        stagedDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

/// Executes the full multi-step GKE deployment workflow:
/// stage source -> generate Dockerfile -> `gcloud builds submit` ->
/// generate `deployment.yaml` -> `gcloud container clusters get-credentials` ->
/// `kubectl apply -f deployment.yaml`.
Future<void> executeGkeDeploy(
  DeployCommand command, {
  DeployProcessRunner? processRunner,
  IOSink? out,
  IOSink? err,
}) async {
  final DeployProcessRunner runProcess =
      processRunner ?? deployProcessRunnerTestingOverride ?? _defaultProcessRunner;
  final String sep = Platform.pathSeparator;
  final bool createdTemp =
      command.tempFolder == null || command.tempFolder!.isEmpty;
  final Directory targetTempDir = createdTemp
      ? Directory.systemTemp.createTempSync('adk_gke_deploy_')
      : Directory(command.tempFolder!);
  targetTempDir.createSync(recursive: true);

  try {
    final DockerDeployer stagingDeployer = DockerDeployer(
      processRunner: runProcess,
    );
    await stagingDeployer.deploy(
      agentFolder: command.agentFolder ?? '.',
      project: command.project,
      region: command.region,
      serviceName: command.service,
      appName: command.appName,
      tempFolder: targetTempDir.path,
      port: command.port,
      traceToCloud: command.traceToCloud,
      otelToCloud: command.otelToCloud,
      withUi: command.withUi,
      adkVersion: command.adkVersion,
      logLevel: command.logLevel,
      sessionServiceUri: command.sessionServiceUri,
      artifactServiceUri: command.artifactServiceUri,
      memoryServiceUri: command.memoryServiceUri,
      useLocalStorage: command.useLocalStorage,
      allowOrigins: command.allowOrigins,
      a2a: command.a2a,
      triggerSources: command.triggerSources,
      triggerOidcAudience: command.triggerOidcAudience,
      triggerOidcServiceAccounts: command.triggerOidcServiceAccounts,
      extraPackages: command.extraPackages,
      pythonVersion: command.pythonVersion ?? defaultPythonVersion,
      buildImage: false,
      validateAgentImport: command.validateAgentImport,
    );

    final String effectiveAdkVersion = command.adkVersion ?? adkPackageVersion;
    final String deploymentYaml =
        '''
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${command.service}
  labels:
    app.kubernetes.io/name: adk-agent
    app.kubernetes.io/version: $effectiveAdkVersion
    app.kubernetes.io/instance: ${command.service}
    app.kubernetes.io/managed-by: adk-cli
spec:
  replicas: 1
  selector:
    matchLabels:
      app: ${command.service}
  template:
    metadata:
      labels:
        app: ${command.service}
        app.kubernetes.io/name: adk-agent
        app.kubernetes.io/version: $effectiveAdkVersion
        app.kubernetes.io/instance: ${command.service}
        app.kubernetes.io/managed-by: adk-cli
    spec:
      containers:
      - name: ${command.service}
        image: ${command.image}
        ports:
        - containerPort: ${command.port}
        env:
        - name: GOOGLE_GENAI_USE_ENTERPRISE
          value: "1"
        - name: GOOGLE_CLOUD_PROJECT
          value: "${command.project}"
        - name: GOOGLE_CLOUD_LOCATION
          value: "${command.region}"
---
apiVersion: v1
kind: Service
metadata:
  name: ${command.service}
spec:
  type: ${command.serviceType}
  selector:
    app: ${command.service}
  ports:
  - port: 80
    targetPort: ${command.port}
''';
    final File deploymentYamlFile = File(
      '${targetTempDir.path}${sep}deployment.yaml',
    )..writeAsStringSync(deploymentYaml);

    final List<List<String>> plan = toGkePlan(
      DeployCommand(
        service: command.service,
        project: command.project,
        region: command.region,
        image: command.image,
        tempFolder: targetTempDir.path,
        clusterName: command.clusterName,
        serviceType: command.serviceType,
        logLevel: command.logLevel,
        extraPackages: command.extraPackages,
        pythonVersion: command.pythonVersion,
        extraArgs: command.extraArgs,
      ),
    );
    // Ensure kubectl points at the generated manifest path.
    plan[2] = <String>['kubectl', 'apply', '-f', deploymentYamlFile.path];

    for (final List<String> step in plan) {
      final ProcessResult res = await runProcess(step.first, step.sublist(1));
      if (res.exitCode != 0) {
        throw ProcessException(
          step.first,
          step.sublist(1),
          '${res.stderr}'.trim(),
          res.exitCode,
        );
      }
    }
  } finally {
    if (createdTemp && targetTempDir.existsSync()) {
      try {
        targetTempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

void _copyAgentDirectorySync(Directory source, Directory destination) {
  final String sep = Platform.pathSeparator;
  for (final FileSystemEntity entity in source.listSync(followLinks: false)) {
    final String name = entity.uri.pathSegments
        .where((String s) => s.isNotEmpty)
        .last;
    if (entity is Directory) {
      final Directory nextDir = Directory('${destination.path}$sep$name')
        ..createSync(recursive: true);
      _copyAgentDirectorySync(entity, nextDir);
    } else if (entity is File) {
      entity.copySync('${destination.path}$sep$name');
    }
  }
}
