/// ADK CLI toolchain entrypoints and programmatic runners.
///
/// ```dart
/// import 'package:adk/cli.dart';
///
/// Future<void> main(List<String> args) async {
///   final exitCode = await runAdkCli(args);
/// }
/// ```
library;

export 'src/cli/cli_tools_click.dart' show main;
export 'src/cli/_cli_generate_agent_card.dart';
export 'src/cli/_dev_deploy.dart';
export 'src/cli/_telemetry/__init__.dart';
export 'src/cli/adk_web_server.dart';
export 'src/cli/agent_graph.dart';
export 'src/cli/agent_test_runner.dart';
export 'src/cli/api_server.dart';
export 'src/cli/cli.dart' hide runAdkCli;
export 'src/cli/cli_create.dart';
export 'src/cli/cli_deploy.dart';
export 'src/cli/http_agent_engine_runtimes_client.dart';
export 'src/cli/cli_eval.dart';
export 'src/cli/conformance/__init__.dart';
export 'src/cli/deployers/__init__.dart';
export 'src/cli/dev_server.dart';
export 'src/cli/fast_api.dart';
export 'src/cli/plugins/__init__.dart';
export 'src/cli/service_registry.dart';
export 'src/cli/trigger_routes.dart';
export 'src/cli/utils/__init__.dart';
export 'src/cli/utils/dot_adk_folder.dart';
export 'src/cli/utils/service_factory.dart';
export 'src/cli/utils/state.dart';
export 'src/dev/cli.dart'
    show
        AdkCommandType,
        CliUsageError,
        ParsedAdkCommand,
        runAdkCli,
        runAdkCliWithAgentFactories,
        parseAdkCliArgs,
        adkUsage;
export 'src/dev/dart_agent_launcher.dart';
export 'src/dev/project.dart';
export 'src/dev/runtime.dart';
export 'src/dev/web_server.dart';
export 'src/adk_cli_runner.dart';
export 'src/system_info.dart';
export 'src/version.dart';
