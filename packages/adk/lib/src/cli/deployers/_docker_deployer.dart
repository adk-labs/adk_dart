/// Docker container deployer for ADK applications.
library;

import 'dart:io';

import '../../version.dart';
import '../cli_deploy.dart'
    show
        buildExtraPackagesReinstall,
        buildExtraPackagesSetup,
        stageExtraPackages,
        validateExtraPackages;
import '_base_deployer.dart';
import '_dockerfile_template.dart';

String _basename(String filePath) {
  final String cleaned = filePath.replaceAll(
    RegExp(r'[/\\]+$'),
    '',
  );
  if (cleaned.isEmpty) {
    return '';
  }
  final List<String> parts = cleaned.split(RegExp(r'[/\\]'));
  return parts.last;
}

/// Builds a Docker deployment context and optionally builds a container image.
class DockerDeployer extends Deployer {
  /// Creates a [DockerDeployer].
  DockerDeployer({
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

  /// Builds CLI arguments representing configured runtime service URIs and flags.
  List<String> getCliEnvArgs({
    int port = 8000,
    bool traceToCloud = false,
    bool otelToCloud = false,
    bool withUi = false,
    String? logLevel,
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
  }) {
    final List<String> args = <String>[
      'adk',
      withUi ? 'web' : 'api_server',
      '--port=$port',
      '--host=0.0.0.0',
    ];
    if (logLevel != null && logLevel.isNotEmpty) {
      args.add('--log_level=$logLevel');
    }
    if (traceToCloud) {
      args.add('--trace_to_cloud');
    }
    if (otelToCloud) {
      args.add('--otel_to_cloud');
    }
    if (sessionServiceUri != null && sessionServiceUri.isNotEmpty) {
      args.add('--session_service_uri=$sessionServiceUri');
    }
    if (artifactServiceUri != null && artifactServiceUri.isNotEmpty) {
      args.add('--artifact_service_uri=$artifactServiceUri');
    }
    if (memoryServiceUri != null && memoryServiceUri.isNotEmpty) {
      args.add('--memory_service_uri=$memoryServiceUri');
    }
    if (!useLocalStorage) {
      args.add('--no-use_local_storage');
    }
    if (a2a) {
      args.add('--a2a');
    }
    if (triggerSources != null && triggerSources.isNotEmpty) {
      args.add('--trigger_sources=$triggerSources');
    }
    if (triggerOidcAudience != null && triggerOidcAudience.isNotEmpty) {
      args.add('--trigger_oidc_audience=$triggerOidcAudience');
    }
    if (triggerOidcServiceAccounts != null &&
        triggerOidcServiceAccounts.isNotEmpty) {
      args.add('--trigger_oidc_service_accounts=$triggerOidcServiceAccounts');
    }
    final List<String> resolvedOrigins = <String>[
      if (allowOrigins != null)
        ...allowOrigins
            .map((String origin) => origin.trim())
            .where((String origin) => origin.isNotEmpty)
      else if (origins != null && origins.isNotEmpty)
        ...origins
            .split(',')
            .map((String origin) => origin.trim())
            .where((String origin) => origin.isNotEmpty),
    ];
    for (final String origin in resolvedOrigins) {
      args.add('--allow_origins=$origin');
    }
    return args;
  }

  /// Converts [envVars] (`KEY=VALUE`) into Docker `-e` arguments.
  List<String> buildDockerEnvArgs(List<String>? envVars) {
    if (envVars == null || envVars.isEmpty) {
      return const <String>[];
    }
    final List<String> args = <String>[];
    for (final String item in envVars) {
      final String trimmed = item.trim();
      if (trimmed.isNotEmpty) {
        args.addAll(<String>['-e', trimmed]);
      }
    }
    return args;
  }

  /// Returns Docker `--env-file` arguments if a `.env` file exists in [agentFolder].
  List<String> getEnvFileArg(String agentFolder) {
    final File envFile = File('$agentFolder${Platform.pathSeparator}.env');
    if (envFile.existsSync()) {
      return <String>['--env-file', envFile.path];
    }
    return const <String>[];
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
    List<String>? extraGcloudArgs,
    List<String>? extraPackages,
    List<String> envVars = const <String>[],
    List<String> providerArgs = const <String>[],
    String pythonVersion = defaultPythonVersion,
    bool buildImage = true,
    bool? runContainer,
    bool validateAgentImport = false,
  }) async {
    final String safePythonVersion = validatePythonVersion(pythonVersion);
    final Directory srcDir = Directory(agentFolder);
    if (!srcDir.existsSync()) {
      throw ArgumentError.value(
        agentFolder,
        'agentFolder',
        'Agent folder does not exist.',
      );
    }

    final List<String> resolvedExtraPackages = extraPackages ?? const <String>[];
    if (resolvedExtraPackages.isNotEmpty) {
      validateExtraPackages(resolvedExtraPackages);
    }

    final String effectiveAppName = validateAppName(
      (appName == null || appName.trim().isEmpty)
          ? _basename(srcDir.absolute.path)
          : appName.trim(),
    );
    final Directory targetTempDir = tempFolder != null && tempFolder.isNotEmpty
        ? Directory(tempFolder)
        : Directory.systemTemp.createTempSync('adk_docker_deploy_');
    targetTempDir.createSync(recursive: true);

    final String sep = Platform.pathSeparator;
    final Directory destAgentDir = Directory(
      '${targetTempDir.path}${sep}agents$sep$effectiveAppName',
    );
    destAgentDir.createSync(recursive: true);
    _copyDirectorySync(srcDir, destAgentDir);

    final ({bool hasRequirements, bool hasLocalDeps}) reqInfo =
        inspectRequirements('${destAgentDir.path}${sep}requirements.txt');
    final bool hasRequirementsTxt = reqInfo.hasRequirements;
    final ({String pre, String post}) depLayers = agentDepsInstallLayers(
      effectiveAppName,
      hasRequirements: reqInfo.hasRequirements,
      hasLocalDeps: reqInfo.hasLocalDeps,
    );

    String extraPackagesSetup = '';
    String reinstallExtraPackages = '';
    if (resolvedExtraPackages.isNotEmpty) {
      final ({List<String> plainPackages, List<String> installablePackages})
      staged = stageExtraPackages(
        targetTempDir: targetTempDir,
        extraPackages: resolvedExtraPackages,
      );
      extraPackagesSetup = buildExtraPackagesSetup(
        plainPackages: staged.plainPackages,
        installablePackages: staged.installablePackages,
      );
      reinstallExtraPackages = buildExtraPackagesReinstall(
        stagedExtraPackages: <String>[
          ...staged.plainPackages,
          ...staged.installablePackages,
        ],
        buildContext: targetTempDir.path,
        hasRequirements: hasRequirementsTxt,
      );
    }

    final List<String> cmdArgs = <String>[
      ...getCliEnvArgs(
        port: port,
        traceToCloud: traceToCloud,
        otelToCloud: otelToCloud,
        withUi: withUi,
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
      ),
      '/app/agents',
    ];

    final String gcpEnvVars = <String>[
      if (project != null && project.isNotEmpty)
        'ENV GOOGLE_CLOUD_PROJECT=${validateDockerfileLiteral(project, fieldName: 'project')}',
      if (region != null && region.isNotEmpty)
        'ENV GOOGLE_CLOUD_LOCATION=${validateDockerfileLiteral(region, fieldName: 'region')}',
    ].join('\n');

    final bool hasPubspecYaml =
        File('${destAgentDir.path}${sep}pubspec.yaml').existsSync();
    final bool hasPyprojectToml =
        File('${destAgentDir.path}${sep}pyproject.toml').existsSync();
    final String detectedRuntime =
        (hasPubspecYaml && !hasRequirementsTxt && !hasPyprojectToml)
            ? 'dart'
            : 'python';
    final String dockerfileContent = renderDockerfile(
      appName: effectiveAppName,
      port: port,
      cmdArgs: cmdArgs,
      pythonVersion: safePythonVersion,
      adkVersion: adkVersion ?? adkPackageVersion,
      gcpEnvVars: gcpEnvVars,
      hasRequirementsTxt: hasRequirementsTxt,
      hasLocalDeps: reqInfo.hasLocalDeps,
      installAgentDepsPre: depLayers.pre,
      installAgentDepsPost: depLayers.post,
      extraPackagesSetup: extraPackagesSetup,
      reinstallExtraPackages: reinstallExtraPackages,
      validateAgentImport: validateAgentImport,
      traceToCloud: traceToCloud,
      otelToCloud: otelToCloud,
      runtime: detectedRuntime,
    );

    File('${targetTempDir.path}${sep}Dockerfile').writeAsStringSync(
      dockerfileContent,
    );

    if (buildImage) {
      final String imageTag = (serviceName != null && serviceName.isNotEmpty)
          ? serviceName
          : effectiveAppName.toLowerCase();
      final List<String> buildArgs = <String>[
        'build',
        '-t',
        imageTag,
        targetTempDir.path,
      ];
      final ProcessResult buildResult = await _processRunner(
        'docker',
        buildArgs,
      );
      if (buildResult.exitCode != 0) {
        throw ProcessException(
          'docker',
          buildArgs,
          '${buildResult.stderr}'.trim(),
          buildResult.exitCode,
        );
      }

      if (runContainer ?? true) {
        final List<String> runArgs = <String>[
          'run',
          '-d',
          '-p',
          '$port:$port',
          ...providerArgs,
          ...getEnvFileArg(agentFolder),
          ...buildDockerEnvArgs(envVars),
          imageTag,
        ];
        final ProcessResult runResult = await _processRunner('docker', runArgs);
        if (runResult.exitCode != 0) {
          throw ProcessException(
            'docker',
            runArgs,
            '${runResult.stderr}'.trim(),
            runResult.exitCode,
          );
        }
      }
    }
  }
}

void _copyDirectorySync(Directory source, Directory destination) {
  final String sep = Platform.pathSeparator;
  for (final FileSystemEntity entity in source.listSync(followLinks: false)) {
    final String name = _basename(entity.path);
    if (entity is Directory) {
      final Directory nextDir = Directory('${destination.path}$sep$name');
      nextDir.createSync(recursive: true);
      _copyDirectorySync(entity, nextDir);
    } else if (entity is File) {
      entity.copySync('${destination.path}$sep$name');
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
