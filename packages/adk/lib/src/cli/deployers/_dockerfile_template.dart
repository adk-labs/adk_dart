/// Dockerfile template and rendering helpers for ADK container deployments.
library;

import 'dart:convert';
import 'dart:io';

/// Default Python version used in generated ADK container `Dockerfile`s.
const String defaultPythonVersion = '3.11';

final RegExp _appNamePattern = RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,62}$');
final RegExp _pythonVersionPattern = RegExp(
  r'^3\.(1[1-9]|[2-9][0-9])(?:\.[0-9]+)?$',
);
final RegExp _controlCharPattern = RegExp(r'[\x00-\x1f\x7f]');

/// Validates that [appName] is safe for use in a Dockerfile and filesystem path.
String validateAppName(String appName) {
  if (appName.isEmpty || !_appNamePattern.hasMatch(appName)) {
    throw ArgumentError.value(
      appName,
      'appName',
      'Invalid app name. Must contain only letters, digits, hyphens, underscores, and periods (1-63 characters, starting with a letter, digit, hyphen, or underscore).',
    );
  }
  return appName;
}

/// Validates that [pythonVersion] is a safe Python 3.11+ version string.
String validatePythonVersion(String pythonVersion) {
  if (pythonVersion.isEmpty || !_pythonVersionPattern.hasMatch(pythonVersion)) {
    throw ArgumentError.value(
      pythonVersion,
      'pythonVersion',
      'Invalid Python version format. Expected a Python 3.11+ version string such as "3.11", "3.12", or "3.12.1".',
    );
  }
  return pythonVersion;
}

/// Validates that [value] contains no newline or control characters that could
/// inject Dockerfile instructions.
String validateDockerfileLiteral(String value, {String fieldName = 'value'}) {
  if (_controlCharPattern.hasMatch(value)) {
    throw ArgumentError.value(
      value,
      fieldName,
      'Control characters and newlines are not allowed in Dockerfile literals.',
    );
  }
  return value;
}

/// Renders a list of command tokens into a Dockerfile JSON `EXEC` array string.
String toExecForm(List<String> args) {
  for (final String arg in args) {
    validateDockerfileLiteral(arg, fieldName: 'args');
  }
  return jsonEncode(args);
}

/// Template string for generating an ADK container `Dockerfile`.
const String dockerfileTemplate = '''
FROM python:{python_version}-slim
WORKDIR /app

# Create a non-root user
RUN adduser --disabled-password --gecos "" myuser

# Optional Agent Gateway intercept CA (Cloud Build build-arg)
ARG AGENT_GATEWAY_ROOT_CERTIFICATES
RUN if [ -n "\$AGENT_GATEWAY_ROOT_CERTIFICATES" ]; then \\
      mkdir -p /usr/local/share/ca-certificates && \\
      echo "\$AGENT_GATEWAY_ROOT_CERTIFICATES" > /usr/local/share/ca-certificates/agw-ca.crt && \\
      update-ca-certificates; \\
    fi
ENV REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
ENV SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
ENV GRPC_DEFAULT_SSL_ROOTS_FILE_PATH=/etc/ssl/certs/ca-certificates.crt

# Switch to the non-root user
USER myuser

# Set up environment variables - Start
ENV PATH="/home/myuser/.local/bin:\$PATH"
{gcp_env_vars}
# Set up environment variables - End

# Install ADK - Start
{install_adk}
# Install ADK - End

{extra_packages_setup}{install_agent_deps_pre}

# Copy agent - Start
COPY --chown=myuser:myuser "agents/{app_name}/" "/app/agents/{app_name}/"
# Copy agent - End{install_agent_deps_post}
{reinstall_extra_packages}
# Remove dev_server.py to ensure production-safe endpoints only (disabling dev endpoints in production)
RUN python -c "import os, glob, google.adk.cli as cli; d = os.path.dirname(cli.__file__); [os.remove(f) for f in glob.glob(os.path.join(d, 'dev_server*'))]; [os.remove(f) for f in glob.glob(os.path.join(d, '__pycache__', 'dev_server*'))]" || true

EXPOSE {port}

{cmd_instruction}
''';

/// Alias matching the Python constant name `DOCKERFILE_TEMPLATE`.
// ignore: constant_identifier_names
const String DOCKERFILE_TEMPLATE = dockerfileTemplate;

/// Renders the container `CMD` instruction in exec form.
///
/// When [validateAgentImport] is `true`, wraps `startCommandArgs` so the `adk`
/// CLI runs in-process and preloads [appName] on the server's `AgentLoader` at
/// container startup before binding `PORT`.
String renderStartCommand(
  String appName,
  List<String> startCommandArgs, {
  bool validateAgentImport = false,
}) {
  if (!validateAgentImport) {
    return 'CMD ${toExecForm(startCommandArgs)}';
  }
  final String safeAppName = validateAppName(appName);
  final String code =
      'import inspect\n'
      'import sys\n'
      'from google.adk.cli import fast_api\n'
      '_orig_get_fast_api_app = fast_api.get_fast_api_app\n'
      'def _get_fast_api_app(*args, **kwargs):\n'
      '  fast_api.get_fast_api_app = _orig_get_fast_api_app\n'
      '  _params = inspect.signature(_orig_get_fast_api_app).parameters\n'
      '  _supports_loader = (\n'
      '      "agent_loader" in _params\n'
      '      or any(\n'
      '          p.kind == inspect.Parameter.VAR_KEYWORD\n'
      '          for p in _params.values()\n'
      '      )\n'
      '  )\n'
      '  loader = None\n'
      '  if _supports_loader:\n'
      '    loader = kwargs.get("agent_loader")\n'
      '    if loader is None and "agents_dir" in kwargs:\n'
      '      try:\n'
      '        from google.adk.cli.utils.agent_loader import AgentLoader\n'
      '      except ImportError:\n'
      '        AgentLoader = None\n'
      '      loader_cls = (\n'
      '          fast_api.NestedAgentLoader\n'
      '          if kwargs.get("web") and hasattr(fast_api,'
      ' "NestedAgentLoader")\n'
      '          else getattr(fast_api, "AgentLoader", AgentLoader)\n'
      '      )\n'
      '      if loader_cls is not None:\n'
      '        loader = loader_cls(kwargs["agents_dir"])\n'
      '        kwargs["agent_loader"] = loader\n'
      '  app = _orig_get_fast_api_app(*args, **kwargs)\n'
      '  if loader is not None:\n'
      '    loader.load_agent("$safeAppName")\n'
      '  elif "agents_dir" in kwargs:\n'
      '    try:\n'
      '      from google.adk.cli.utils.agent_loader import AgentLoader\n'
      '    except ImportError:\n'
      '      pass\n'
      '    else:\n'
      '      AgentLoader(kwargs["agents_dir"]).load_agent("$safeAppName")\n'
      '  return app\n'
      'fast_api.get_fast_api_app = _get_fast_api_app\n'
      'from google.adk.cli.cli_tools_click import main\n'
      'sys.argv = sys.argv[1:]\n'
      'sys.exit(main())';
  return 'CMD ${jsonEncode(<String>['python', '-c', code, ...startCommandArgs])}';
}

const List<String> _archiveExtensions = <String>[
  '.whl',
  '.zip',
  '.tar',
  '.tar.gz',
  '.tgz',
  '.tar.bz2',
  '.tbz',
  '.tar.xz',
  '.txz',
  '.tlz',
  '.tar.lz',
  '.tar.lzma',
];
final RegExp _commentPattern = RegExp(r'(^|\s+)#.*$');
final RegExp _normalRequirementPattern = RegExp(
  r'^[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?(?:\[[A-Za-z0-9._,\s-]+\])?(?:\s*(?:===|==|~=|!=|<=|>=|<|>)\s*[^;\s,]+(?:\s*,\s*(?:===|==|~=|!=|<=|>=|<|>)\s*[^;\s,]+)*)?(?:\s*;.*)?$',
);

/// Returns `true` when [requirementsContent] may reference local paths,
/// archives, pip options, or direct URLs that require copying source first.
bool hasLocalPathDependency(String requirementsContent) {
  for (final String rawLine in const LineSplitter().convert(
    requirementsContent,
  )) {
    if (rawLine.endsWith(r'\')) {
      return true;
    }
    final String line = rawLine.replaceAll(_commentPattern, '').trim();
    if (line.isEmpty) {
      continue;
    }
    if (line.startsWith('-') ||
        line.contains('@') ||
        line.contains('://') ||
        line.startsWith('.') ||
        line.startsWith('/')) {
      return true;
    }
    final String namePart = line
        .split(RegExp(r'[\s\[=<>!~;]'))
        .first
        .toLowerCase();
    if (_archiveExtensions.any(namePart.endsWith)) {
      return true;
    }
    if (!_normalRequirementPattern.hasMatch(line)) {
      return true;
    }
  }
  return false;
}

/// Inspects a `requirements.txt` path and reports `(hasRequirements, hasLocalDeps)`.
({bool hasRequirements, bool hasLocalDeps}) inspectRequirements(
  String requirementsTxtPath,
) {
  final File file = File(requirementsTxtPath);
  if (!file.existsSync()) {
    return (hasRequirements: false, hasLocalDeps: false);
  }
  try {
    return (
      hasRequirements: true,
      hasLocalDeps: hasLocalPathDependency(file.readAsStringSync()),
    );
  } on Object {
    return (hasRequirements: true, hasLocalDeps: true);
  }
}

/// Returns `(pre, post)` Dockerfile blocks for installing agent dependencies.
///
/// When [hasRequirements] is `true` and [hasLocalDeps] is `false`,
/// `requirements.txt` is copied and installed in `pre` (before copying agent
/// source) to preserve Docker layer caching.
({String pre, String post}) agentDepsInstallLayers(
  String appName, {
  required bool hasRequirements,
  bool hasLocalDeps = false,
}) {
  final String validatedApp = validateAppName(appName);
  if (!hasRequirements) {
    return (
      pre: '\n\n# Install Agent Deps - Start\n# No requirements.txt found.\n# Install Agent Deps - End',
      post: '',
    );
  }
  final String dest = '/app/agents/$validatedApp/requirements.txt';
  final String runInstall =
      'RUN ${toExecForm(<String>['pip', 'install', '-r', dest])}';
  final String layer = hasLocalDeps
      ? runInstall
      : 'COPY --chown=myuser:myuser "agents/$validatedApp/requirements.txt" "$dest"\n$runInstall';
  final String block =
      '\n\n# Install Agent Deps - Start\n$layer\n# Install Agent Deps - End';
  if (hasLocalDeps) {
    return (pre: '', post: block);
  }
  return (pre: block, post: '');
}

/// Renders the Dockerfile snippet for installing agent `requirements.txt` if
/// [hasRequirementsTxt] is `true`.
String renderInstallAgentDeps(
  String appName, {
  required bool hasRequirementsTxt,
}) {
  final String validatedApp = validateAppName(appName);
  if (!hasRequirementsTxt) {
    return '';
  }
  return 'RUN ${toExecForm(<String>['pip', 'install', '-r', '/app/agents/$validatedApp/requirements.txt'])}';
}

/// Renders a complete `Dockerfile` from the provided configuration parameters.
/// Renders a multi-stage Dockerfile for a Dart ADK agent project.
String renderDartDockerfile({
  required String appName,
  required int port,
  String dartVersion = 'stable',
  String gcpEnvVars = '',
  List<String>? cmdArgs,
}) {
  final String safeAppName = validateAppName(appName);
  final String safeDartVersion = validateDockerfileLiteral(
    dartVersion,
    fieldName: 'dartVersion',
  );
  if (port < 1 || port > 65535) {
    throw ArgumentError.value(port, 'port', 'Port must be between 1 and 65535.');
  }
  final List<String> resolvedArgs =
      cmdArgs ??
      <String>[
        'dart',
        'run',
        'adk',
        'api_server',
        '--host',
        '0.0.0.0',
        '--port',
        '$port',
        '/app/agents/$safeAppName',
      ];
  final String envBlock = gcpEnvVars.trim().isEmpty
      ? ''
      : '${gcpEnvVars.trim()}\n';
  return '''
FROM dart:$safeDartVersion AS build
WORKDIR /app
COPY pubspec.* ./
RUN dart pub get
COPY . .
RUN dart pub get --offline

FROM dart:$safeDartVersion-slim
WORKDIR /app
COPY --from=build /app /app
${envBlock}EXPOSE $port
CMD ${toExecForm(resolvedArgs)}
''';
}

/// Renders a Dockerfile for deploying [appName].
///
/// When [runtime] is `'dart'`, emits a Dart container image via
/// [renderDartDockerfile]; otherwise emits the Python container template.
String renderDockerfile({
  required String appName,
  required int port,
  required List<String> cmdArgs,
  String pythonVersion = defaultPythonVersion,
  String adkVersion = '1.0.0',
  String gcpEnvVars = '',
  bool hasRequirementsTxt = false,
  bool hasLocalDeps = false,
  String installAgentDepsPre = '',
  String installAgentDepsPost = '',
  String extraPackagesSetup = '',
  String reinstallExtraPackages = '',
  bool validateAgentImport = false,
  bool traceToCloud = false,
  bool otelToCloud = false,
  String runtime = 'python',
  String dartVersion = 'stable',
}) {
  if (runtime.trim().toLowerCase() == 'dart') {
    return renderDartDockerfile(
      appName: appName,
      port: port,
      dartVersion: dartVersion,
      gcpEnvVars: gcpEnvVars,
      cmdArgs: cmdArgs,
    );
  }
  final String safeAppName = validateAppName(appName);
  final String safePythonVersion = validatePythonVersion(pythonVersion);
  final String safeAdkVersion = validateDockerfileLiteral(
    adkVersion,
    fieldName: 'adkVersion',
  );
  if (port < 1 || port > 65535) {
    throw ArgumentError.value(port, 'port', 'Port must be between 1 and 65535.');
  }
  String resolvedPre = installAgentDepsPre;
  String resolvedPost = installAgentDepsPost;
  if (resolvedPre.isEmpty && resolvedPost.isEmpty) {
    final ({String pre, String post}) layers = agentDepsInstallLayers(
      safeAppName,
      hasRequirements: hasRequirementsTxt,
      hasLocalDeps: hasLocalDeps,
    );
    resolvedPre = layers.pre;
    resolvedPost = layers.post;
  }
  final String cmdInstruction = renderStartCommand(
    safeAppName,
    cmdArgs,
    validateAgentImport: validateAgentImport,
  );
  final bool hasTelemetry =
      traceToCloud ||
      otelToCloud ||
      cmdArgs.contains('--trace_to_cloud') ||
      cmdArgs.contains('--otel_to_cloud');
  final List<String> extras = <String>[
    'a2a',
    if (hasTelemetry) ...<String>['gcp', 'otel-gcp'],
  ];
  final String installAdk =
      'RUN ${toExecForm(<String>['pip', 'install', 'google-adk[${extras.join(',')}]==$safeAdkVersion'])}';

  return dockerfileTemplate
      .replaceAll('{python_version}', safePythonVersion)
      .replaceAll('{gcp_env_vars}', gcpEnvVars.trim())
      .replaceAll('{install_adk}', installAdk)
      .replaceAll('{install_agent_deps_pre}', resolvedPre)
      .replaceAll('{app_name}', safeAppName)
      .replaceAll('{install_agent_deps_post}', resolvedPost)
      .replaceAll('{extra_packages_setup}', extraPackagesSetup.trim())
      .replaceAll('{reinstall_extra_packages}', reinstallExtraPackages.trim())
      .replaceAll('{port}', '$port')
      .replaceAll('{cmd_instruction}', cmdInstruction);
}
