/// Google Cloud Run deployer for ADK applications.
library;

import 'dart:io';

import '_base_deployer.dart';
import '_docker_deployer.dart';
import '_dockerfile_template.dart';

String _basename(String filePath) {
  final String cleaned = filePath.replaceAll(RegExp(r'[/\\]+$'), '');
  if (cleaned.isEmpty) {
    return '';
  }
  return cleaned.split(RegExp(r'[/\\]')).last;
}

/// Reserved `gcloud run deploy` flags that cannot be overridden via extra args.
const Set<String> disallowedGcloudFlags = <String>{
  '--source',
  '--project',
  '--region',
  '--port',
  '--verbosity',
  '--update-env-vars',
};

/// Deploys an ADK application to Google Cloud Run.
class CloudRunDeployer extends Deployer {
  /// Creates a [CloudRunDeployer].
  CloudRunDeployer({
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
    })?
    processRunner,
  }) : _processRunner = processRunner ?? _defaultProcessRunner;

  final Future<ProcessResult> Function(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  })
  _processRunner;

  /// Parses key-value environment variables from a `.env` file at [envFilePath].
  Map<String, String> loadEnvFile(String envFilePath) {
    final File file = File(envFilePath);
    if (!file.existsSync()) {
      return <String, String>{};
    }
    final Map<String, String> env = <String, String>{};
    for (final String rawLine in file.readAsLinesSync()) {
      String line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) {
        continue;
      }
      if (line.startsWith('export ')) {
        line = line.substring('export '.length).trim();
      }
      final int eqIndex = line.indexOf('=');
      if (eqIndex <= 0) {
        continue;
      }
      final String key = line.substring(0, eqIndex).trim();
      String value = line.substring(eqIndex + 1).trim();
      if (value.length >= 2 &&
          ((value.startsWith('"') && value.endsWith('"')) ||
              (value.startsWith("'") && value.endsWith("'")))) {
        value = value.substring(1, value.length - 1);
      }
      if (key.isNotEmpty) {
        env[key] = value;
      }
    }
    return env;
  }

  /// Resolves the Google Cloud project ID from [project], environment, or `gcloud config`.
  Future<String> resolveProject(String? project) async {
    if (project != null && project.trim().isNotEmpty) {
      return project.trim();
    }
    final String? envProject =
        Platform.environment['GOOGLE_CLOUD_PROJECT'] ??
        Platform.environment['GCLOUD_PROJECT'];
    if (envProject != null && envProject.trim().isNotEmpty) {
      return envProject.trim();
    }
    final ProcessResult result = await _processRunner('gcloud', const <String>[
      'config',
      'get-value',
      'project',
    ]);
    final String resolved = '${result.stdout}'.trim();
    if (result.exitCode != 0 || resolved.isEmpty || resolved == '(unset)') {
      throw StateError(
        'Failed to resolve Google Cloud project. Pass --project or set gcloud config project.',
      );
    }
    return resolved;
  }

  /// Validates that [extraGcloudArgs] does not contain reserved flags.
  List<String> validateGcloudExtraArgs(
    List<String>? extraGcloudArgs, {
    Set<String>? adkManagedArgs,
  }) {
    if (extraGcloudArgs == null || extraGcloudArgs.isEmpty) {
      return const <String>[];
    }
    final Set<String> disallowed = adkManagedArgs ?? disallowedGcloudFlags;
    for (final String arg in extraGcloudArgs) {
      final String flagName = arg.split('=').first.trim();
      if (disallowed.contains(flagName)) {
        throw ArgumentError.value(
          arg,
          'extraGcloudArgs',
          'Flag $flagName is managed by CloudRunDeployer and cannot be passed in extraGcloudArgs.',
        );
      }
    }
    return List<String>.from(extraGcloudArgs);
  }

  /// Serializes [envVars] into a `gcloud --update-env-vars` compatible string.
  String buildEnvVarsString(Map<String, String> envVars) {
    if (envVars.isEmpty) {
      return '';
    }
    return envVars.entries
        .map((MapEntry<String, String> entry) => '${entry.key}=${entry.value}')
        .join(',');
  }

  /// Combines default Google Cloud environment variables with [envVars],
  /// with [envVars] taking precedence.
  Map<String, String> addGcpEnvVars(
    Map<String, String> envVars, {
    required String project,
    String? region,
  }) {
    final Map<String, String> merged = <String, String>{
      'GOOGLE_GENAI_USE_ENTERPRISE': '1',
      if (project.isNotEmpty) 'GOOGLE_CLOUD_PROJECT': project,
      if (region != null && region.isNotEmpty) 'GOOGLE_CLOUD_LOCATION': region,
      ...envVars,
    };
    return merged;
  }

  Map<String, String> _parseCliEnvVars(List<String> envVars) {
    final Map<String, String> parsed = <String, String>{};
    for (final String item in envVars) {
      final String trimmed = item.trim();
      final int eqIdx = trimmed.indexOf('=');
      if (eqIdx > 0) {
        parsed[trimmed.substring(0, eqIdx).trim()] = trimmed
            .substring(eqIdx + 1)
            .trim();
      }
    }
    return parsed;
  }

  @override
  Future<void> deploy({
    required String agentFolder,
    String? project,
    String? region,
    String? serviceName,
    String? appName,
    String? tempFolder,
    int port = 8000,
    bool traceToCloud = false,
    bool otelToCloud = false,
    bool withUi = false,
    String? adkVersion,
    String? logLevel,
    String verbosity = 'info',
    String? sessionServiceUri,
    String? artifactServiceUri,
    String? memoryServiceUri,
    bool useLocalStorage = true,
    String? origins,
    List<String>? allowOrigins,
    bool a2a = false,
    String? triggerSources,
    String? triggerOidcAudience,
    String? triggerOidcServiceAccounts,
    bool withCloudRunSandbox = false,
    List<String>? extraGcloudArgs,
    List<String> providerArgs = const <String>[],
    List<String> envVars = const <String>[],
    List<String>? extraPackages,
    String pythonVersion = defaultPythonVersion,
    bool validateAgentImport = false,
  }) async {
    final String safePythonVersion = validatePythonVersion(pythonVersion);

    // Extract GOOGLE_CLOUD_PROJECT and GOOGLE_CLOUD_LOCATION from .env BEFORE
    // resolveProject, without dumping all .env keys into --update-env-vars.
    final Map<String, String> envFromFile = loadEnvFile(
      '$agentFolder${Platform.pathSeparator}.env',
    );
    String? effectiveProject = (project != null && project.trim().isNotEmpty)
        ? project.trim()
        : null;
    final String? dotEnvProject = envFromFile['GOOGLE_CLOUD_PROJECT'];
    if (effectiveProject == null &&
        dotEnvProject != null &&
        dotEnvProject.trim().isNotEmpty) {
      effectiveProject = dotEnvProject.trim();
    }

    String? effectiveRegion = (region != null && region.trim().isNotEmpty)
        ? region.trim()
        : null;
    final String? dotEnvRegion = envFromFile['GOOGLE_CLOUD_LOCATION'];
    if (effectiveRegion == null &&
        dotEnvRegion != null &&
        dotEnvRegion.trim().isNotEmpty) {
      effectiveRegion = dotEnvRegion.trim();
    }

    final String resolvedProject = await resolveProject(effectiveProject);

    final Set<String> adkManagedArgs = <String>{
      '--source',
      '--project',
      '--port',
      '--verbosity',
      '--update-env-vars',
      if (effectiveRegion != null) '--region',
      if (withCloudRunSandbox) '--sandbox-launcher',
    };
    final List<String> allExtraArgs = <String>[
      ...?extraGcloudArgs,
      ...providerArgs,
    ];
    final List<String> validatedExtraArgs = validateGcloudExtraArgs(
      allExtraArgs,
      adkManagedArgs: adkManagedArgs,
    );

    final Directory targetTempDir = tempFolder != null && tempFolder.isNotEmpty
        ? Directory(tempFolder)
        : Directory.systemTemp.createTempSync('adk_cloud_run_deploy_');
    final bool createdTemp = tempFolder == null || tempFolder.isEmpty;

    try {
      final DockerDeployer dockerDeployer = DockerDeployer(
        processRunner: _processRunner,
      );
      await dockerDeployer.deploy(
        agentFolder: agentFolder,
        project: resolvedProject,
        region: effectiveRegion,
        serviceName: serviceName,
        appName: appName,
        tempFolder: targetTempDir.path,
        port: port,
        traceToCloud: traceToCloud,
        otelToCloud: otelToCloud,
        withUi: withUi,
        adkVersion: adkVersion,
        logLevel: logLevel,
        sessionServiceUri: sessionServiceUri,
        artifactServiceUri: artifactServiceUri,
        memoryServiceUri: memoryServiceUri,
        useLocalStorage: useLocalStorage,
        origins: origins,
        allowOrigins: allowOrigins,
        a2a: a2a,
        triggerSources: triggerSources,
        triggerOidcAudience: triggerOidcAudience,
        triggerOidcServiceAccounts: triggerOidcServiceAccounts,
        extraPackages: extraPackages,
        pythonVersion: safePythonVersion,
        buildImage: false,
        validateAgentImport: validateAgentImport,
      );

      final String resolvedServiceName =
          (serviceName != null && serviceName.trim().isNotEmpty)
          ? serviceName.trim()
          : (appName != null && appName.trim().isNotEmpty)
          ? appName.trim().toLowerCase().replaceAll('_', '-')
          : _basename(agentFolder).toLowerCase().replaceAll('_', '-');

      final Map<String, String> cliEnvMap = _parseCliEnvVars(envVars);
      final Map<String, String> effectiveEnv = addGcpEnvVars(
        cliEnvMap,
        project: resolvedProject,
        region: effectiveRegion,
      );
      final String envVarsArg = buildEnvVarsString(effectiveEnv);

      final List<String> userLabels = <String>[];
      final List<String> extraArgsWithoutLabels = <String>[];
      for (final String arg in validatedExtraArgs) {
        if (arg.startsWith('--labels=')) {
          userLabels.add(arg.substring('--labels='.length));
        } else {
          extraArgsWithoutLabels.add(arg);
        }
      }
      final String labelsArg = <String>['created-by=adk', ...userLabels].join(',');

      final String resolvedVerbosity =
          (logLevel != null && logLevel.trim().isNotEmpty)
          ? logLevel.trim().toLowerCase()
          : verbosity.trim().toLowerCase();

      final List<String> gcloudArgs = <String>[
        if (withCloudRunSandbox) 'beta',
        'run',
        'deploy',
        resolvedServiceName,
        '--source',
        targetTempDir.path,
        '--project',
        resolvedProject,
        if (effectiveRegion != null) ...<String>['--region', effectiveRegion],
        '--port',
        '$port',
        if (envVarsArg.isNotEmpty) ...<String>['--update-env-vars', envVarsArg],
        '--verbosity',
        resolvedVerbosity,
        if (withCloudRunSandbox) '--sandbox-launcher',
        '--labels',
        labelsArg,
        ...extraArgsWithoutLabels,
      ];

      final ProcessResult result = await _processRunner('gcloud', gcloudArgs);
      if (result.exitCode != 0) {
        throw ProcessException(
          'gcloud',
          gcloudArgs,
          '${result.stderr}'.trim(),
          result.exitCode,
        );
      }
    } finally {
      if (createdTemp && targetTempDir.existsSync()) {
        try {
          targetTempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  }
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
