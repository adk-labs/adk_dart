import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk/src/cli/_dev_deploy.dart';
import 'package:adk/src/cli/cli_deploy.dart';
import 'package:adk/src/cli/deployers/_cloud_run_deployer.dart';
import 'package:adk/src/cli/deployers/_docker_deployer.dart';
import 'package:adk/src/cli/deployers/_dockerfile_template.dart';
import 'package:test/test.dart';

class _CapturedSink {
  _CapturedSink() : _controller = StreamController<List<int>>() {
    _controller.stream.listen(_bytes.addAll);
    sink = IOSink(_controller.sink);
  }

  final StreamController<List<int>> _controller;
  final List<int> _bytes = <int>[];
  late final IOSink sink;

  Future<String> closeAndRead() async {
    await sink.flush();
    await sink.close();
    await _controller.done;
    return utf8.decode(_bytes);
  }
}

class _FakeStreamingProcess implements Process {
  _FakeStreamingProcess({
    required this.exitCodeFuture,
    String stdoutText = '',
  }) : _stdoutController = StreamController<List<int>>(),
       _stderrController = StreamController<List<int>>() {
    if (stdoutText.isNotEmpty) {
      _stdoutController.add(utf8.encode(stdoutText));
    }
    unawaited(
      exitCodeFuture.then((_) async {
        await _stdoutController.close();
        await _stderrController.close();
      }),
    );
  }

  final Future<int> exitCodeFuture;
  final StreamController<List<int>> _stdoutController;
  final StreamController<List<int>> _stderrController;

  @override
  Future<int> get exitCode => exitCodeFuture;

  @override
  Stream<List<int>> get stdout => _stdoutController.stream;

  @override
  Stream<List<int>> get stderr => _stderrController.stream;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  int get pid => 12345;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}

void main() {
  group('P0/P1/P2 CLI deployers & _dev_deploy parity', () {
    late Directory tempRoot;
    late Directory agentDir;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('adk_unit15_deploy_');
      agentDir = Directory('${tempRoot.path}/my_agent')
        ..createSync(recursive: true);
      File('${agentDir.path}/__init__.py').writeAsStringSync('');
      File('${agentDir.path}/agent.py').writeAsStringSync('root_agent = None\n');
    });

    tearDown(() {
      deployProcessRunnerTestingOverride = null;
      devDeployGcloudRunnerTestingOverride = null;
      devDeployProcessStarterTestingOverride = null;
      if (tempRoot.existsSync()) {
        tempRoot.deleteSync(recursive: true);
      }
    });

    test('Dockerfile template uses exec-form pip install, extras, CA certs, and widened appName', () {
      expect(validateAppName('my.app_1-2'), 'my.app_1-2');
      expect(() => validateAppName('.leading-dot'), throwsArgumentError);
      expect(() => validateAppName('a' * 64), throwsArgumentError);

      final String dockerfile = renderDockerfile(
        appName: 'my.app_1-2',
        port: 8080,
        cmdArgs: const <String>['adk', 'api_server', '/app/agents'],
        adkVersion: '1.2.0',
        hasRequirementsTxt: true,
        traceToCloud: true,
      );

      expect(dockerfile, contains('ARG AGENT_GATEWAY_ROOT_CERTIFICATES'));
      expect(
        dockerfile,
        contains('RUN ["pip","install","google-adk[a2a,gcp,otel-gcp]==1.2.0"]'),
      );
      expect(
        dockerfile,
        contains('RUN ["pip","install","-r","/app/agents/my.app_1-2/requirements.txt"]'),
      );
      expect(dockerfile, isNot(contains('RUN pip install')));
    });

    test('DockerDeployer defaults to build + run -d with env-file, -e, and provider_args', () async {
      File('${agentDir.path}/.env').writeAsStringSync('SECRET=1\n');
      final List<(String, List<String>)> calls = <(String, List<String>)>[];
      final DockerDeployer deployer = DockerDeployer(
        processRunner: (
          String executable,
          List<String> arguments, {
          String? workingDirectory,
        }) async {
          calls.add((executable, arguments));
          return ProcessResult(1, 0, '', '');
        },
      );

      await deployer.deploy(
        agentFolder: agentDir.path,
        serviceName: 'my-svc',
        port: 9000,
        envVars: const <String>['FOO=bar'],
        providerArgs: const <String>['--rm'],
        otelToCloud: true,
        a2a: true,
      );

      expect(calls.length, 2);
      expect(calls[0].$1, 'docker');
      expect(calls[0].$2.take(3), <String>['build', '-t', 'my-svc']);
      expect(calls[1].$1, 'docker');
      expect(
        calls[1].$2,
        containsAllInOrder(<String>[
          'run',
          '-d',
          '-p',
          '9000:9000',
          '--rm',
          '--env-file',
          '${agentDir.path}${Platform.pathSeparator}.env',
          '-e',
          'FOO=bar',
          'my-svc',
        ]),
      );
    });

    test('CloudRunDeployer uses --update-env-vars, extracts .env project/region, merges labels, and uses --sandbox-launcher', () async {
      File('${agentDir.path}/.env').writeAsStringSync(
        'GOOGLE_CLOUD_PROJECT=dotenv-proj\n'
        'GOOGLE_CLOUD_LOCATION=europe-west1\n'
        'SECRET_TOKEN=do-not-dump\n',
      );
      final List<(String, List<String>)> calls = <(String, List<String>)>[];
      final CloudRunDeployer deployer = CloudRunDeployer(
        processRunner: (
          String executable,
          List<String> arguments, {
          String? workingDirectory,
        }) async {
          calls.add((executable, arguments));
          return ProcessResult(1, 0, '', '');
        },
      );

      await deployer.deploy(
        agentFolder: agentDir.path,
        serviceName: 'cr-svc',
        port: 8080,
        logLevel: 'DEBUG',
        withCloudRunSandbox: true,
        envVars: const <String>[
          'GOOGLE_GENAI_USE_ENTERPRISE=0',
          'CUSTOM_VAR=hello',
        ],
        providerArgs: const <String>['--labels=team=adk', '--allow-unauthenticated'],
      );

      expect(calls.length, 1);
      final List<String> args = calls.single.$2;
      expect(args.take(4), <String>['beta', 'run', 'deploy', 'cr-svc']);
      expect(args, contains('--sandbox-launcher'));
      expect(args, isNot(contains('--execution-environment=gen2')));
      expect(args, isNot(contains('--set-env-vars')));
      expect(args, contains('--update-env-vars'));
      final String envArg = args[args.indexOf('--update-env-vars') + 1];
      expect(envArg, contains('GOOGLE_GENAI_USE_ENTERPRISE=0'));
      expect(envArg, contains('GOOGLE_CLOUD_PROJECT=dotenv-proj'));
      expect(envArg, contains('GOOGLE_CLOUD_LOCATION=europe-west1'));
      expect(envArg, contains('CUSTOM_VAR=hello'));
      expect(envArg, isNot(contains('SECRET_TOKEN')));
      expect(args[args.indexOf('--labels') + 1], 'created-by=adk,team=adk');
      expect(args, contains('--allow-unauthenticated'));
      expect(args[args.indexOf('--verbosity') + 1], 'debug');
    });

    test('toCloudRun sandbox uses beta + --sandbox-launcher instead of gen2', () {
      final List<String> args = toCloudRun(
        DeployCommand(
          service: 'svc',
          project: 'proj',
          region: 'us-central1',
          image: 'img:latest',
          withCloudRunSandbox: true,
        ),
      );
      expect(args.take(4), <String>['gcloud', 'beta', 'run', 'deploy']);
      expect(args, contains('--sandbox-launcher'));
      expect(args, isNot(contains('--execution-environment=gen2')));
    });

    test('stageAgentEngineFiles stages agent source, agent_engine_app.py, requirements.txt, and Dockerfile', () async {
      final Directory staging = Directory('${tempRoot.path}/ae_stage');
      await stageAgentEngineFiles(
        DeployCommand(
          service: 'ae-svc',
          project: 'proj',
          region: 'us-central1',
          image: 'gcr.io/proj/ae-svc:latest',
          agentFolder: agentDir.path,
          traceToCloud: true,
        ),
        tempFolder: staging.path,
      );

      expect(File('${staging.path}/agent_engine_app.py').existsSync(), isTrue);
      expect(
        File('${staging.path}/agents/my_agent/requirements.txt').existsSync(),
        isTrue,
      );
      expect(File('${staging.path}/Dockerfile').existsSync(), isTrue);
      expect(
        File('${staging.path}/agents/my_agent/agent.py').existsSync(),
        isTrue,
      );
    });

    test('runDeployCommand executes GKE multi-step workflow via processRunner', () async {
      final List<(String, List<String>)> calls = <(String, List<String>)>[];
      final _CapturedSink outCapture = _CapturedSink();
      final _CapturedSink errCapture = _CapturedSink();

      final int exitCode = await runDeployCommand(
        <String>[
          'gke',
          '--project=proj-gke',
          '--region=us-central1',
          '--cluster_name=my-cluster',
          '--service_name=my-gke-svc',
          '--service_type=LoadBalancer',
          '--port=8080',
          '--otel_to_cloud',
          agentDir.path,
        ],
        outSink: outCapture.sink,
        errSink: errCapture.sink,
        processRunner: (
          String executable,
          List<String> arguments, {
          String? workingDirectory,
        }) async {
          calls.add((executable, arguments));
          return ProcessResult(1, 0, '', '');
        },
      );
      await outCapture.closeAndRead();
      await errCapture.closeAndRead();

      expect(exitCode, 0);
      expect(calls.length, 3);
      expect(calls[0].$1, 'gcloud');
      expect(calls[0].$2.take(2), <String>['builds', 'submit']);
      expect(calls[1].$1, 'gcloud');
      expect(calls[1].$2.take(3), <String>['container', 'clusters', 'get-credentials']);
      expect(calls[2].$1, 'kubectl');
      expect(calls[2].$2.take(2), <String>['apply', '-f']);
    });

    test('_dev_deploy request validation, flags, and output parsers match parity', () {
      final AgentEngineDeployRequest aeReq = AgentEngineDeployRequest(
        region: 'global',
        agentEngineId: 'projects/p/locations/us-central1/reasoningEngines/abc_123',
      );
      expect(aeReq.project, isNull);
      expect(aeReq.commonFlags(), <String>['--region=global']);

      final CloudRunDeployRequest crReq = CloudRunDeployRequest.fromJson(
        <String, Object?>{
          'region': 'us-central1',
          'allowUnauthenticated': true,
        },
      );
      expect(
        crReq.targetFlags(),
        contains('--provider-args=--allow-unauthenticated'),
      );

      final GkeDeployRequest gkeReq = GkeDeployRequest(
        region: 'us-central1',
        clusterName: 'my-cluster',
        serviceType: 'LoadBalancer',
      );
      expect(gkeReq.targetFlags(), contains('--service_type=LoadBalancer'));

      final Map<String, Object?> aeNoResource = parseAgentEngineOutput(
        'exited without resource',
        exitCode: 0,
      );
      expect(aeNoResource['status'], 'failed');

      final Map<String, Object?> aeLastMatch = parseAgentEngineOutput(
        'projects/p1/locations/us-central1/reasoningEngines/111\n'
        'projects/p2/locations/europe-west1/reasoningEngines/engine_222',
        exitCode: 0,
      );
      expect(aeLastMatch['status'], 'succeeded');
      expect(aeLastMatch['agentEngineId'], 'engine_222');
      expect(
        aeLastMatch['consoleUrl'],
        contains('/vertex-ai/agents/agent-engines/locations/europe-west1/agent-engines/engine_222/playground'),
      );

      final Map<String, Object?> gkeFailed = parseGkeOutput(
        'Step 1\nDeploy failed: boom',
        exitCode: 0,
        serviceName: 'my-svc',
      );
      expect(gkeFailed['status'], 'failed');
    });

    test('detectDeployDefaults walks parent directories, prefers .env over env, loads .agent_engine_config.json, and uses null/environment defaults', () async {
      final Directory nestedAgentsRoot = Directory('${tempRoot.path}/workspace/agents')
        ..createSync(recursive: true);
      File('${tempRoot.path}/workspace/.env').writeAsStringSync(
        'GOOGLE_CLOUD_PROJECT=parent-dotenv-proj\n',
      );
      final Directory nestedApp = Directory('${nestedAgentsRoot.path}/sub_app')
        ..createSync(recursive: true);
      File('${nestedApp.path}/.agent_engine_config.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'display_name': 'Configured Display Name',
          'description': 'Configured Description',
        }),
      );

      final DeployDefaultsResponse defaults = await detectDeployDefaults(
        agentsRoot: nestedAgentsRoot.path,
        appName: 'sub_app',
        environment: <String, String>{
          'GOOGLE_CLOUD_PROJECT': 'proc-env-proj',
          'GOOGLE_CLOUD_LOCATION': 'asia-northeast1',
        },
        gcloudRunner: (List<String> args) async => null,
      );

      expect(defaults.project, 'parent-dotenv-proj');
      expect(defaults.projectSource, 'dotenv');
      expect(defaults.region, 'asia-northeast1');
      expect(defaults.regionSource, 'environment');
      expect(defaults.displayName, 'Configured Display Name');
      expect(defaults.description, 'Configured Description');
      expect(defaults.envFile, endsWith('.env'));

      final DeployDefaultsResponse emptyDefaults = await detectDeployDefaults(
        agentsRoot: nestedAgentsRoot.path,
        appName: 'sub_app',
        environment: const <String, String>{},
        gcloudRunner: (List<String> args) async => null,
      );
      expect(emptyDefaults.region, isNull);
      expect(emptyDefaults.regionSource, isNull);
    });

    test('handleDevDeployRoute emits single-line result marker and returns 409 Conflict for concurrent deploy', () async {
      final Completer<int> holdProcess = Completer<int>();
      final Directory agentsRoot = Directory('${tempRoot.path}/agents')
        ..createSync(recursive: true);
      Directory('${agentsRoot.path}/demo_app').createSync(recursive: true);

      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() async => server.close(force: true));

      server.listen((HttpRequest req) async {
        final bool handled = await handleDevDeployRoute(
          request: req,
          agentsRoot: agentsRoot.path,
          enableWebUi: true,
          isLocalClient: true,
          processStarter: (
            String executable,
            List<String> arguments, {
            String? workingDirectory,
          }) async {
            return _FakeStreamingProcess(
              exitCodeFuture: holdProcess.future,
              stdoutText: 'Service URL: https://demo-app-uc.a.run.app\n',
            );
          },
        );
        if (!handled) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final HttpClient client = HttpClient();
      addTearDown(() => client.close(force: true));

      final HttpClientRequest req1 = await client.postUrl(
        Uri.parse(
          'http://127.0.0.1:${server.port}/dev/apps/demo_app/deploy/cloud_run',
        ),
      );
      req1.write(jsonEncode(<String, Object?>{'region': 'us-central1'}));
      final Future<HttpClientResponse> res1Future = req1.close();

      // Give the first request a moment to claim the in-flight lock.
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final HttpClientRequest req2 = await client.postUrl(
        Uri.parse(
          'http://127.0.0.1:${server.port}/dev/apps/demo_app/deploy/cloud_run',
        ),
      );
      req2.write(jsonEncode(<String, Object?>{'region': 'us-central1'}));
      final HttpClientResponse res2 = await req2.close();
      expect(res2.statusCode, HttpStatus.conflict);
      await res2.drain<void>();

      holdProcess.complete(0);
      final HttpClientResponse res1 = await res1Future;
      expect(res1.statusCode, HttpStatus.ok);
      final String body = await utf8.decoder.bind(res1).join();
      final List<String> markerLines = body
          .split('\n')
          .where((String l) => l.startsWith('$resultMarker '))
          .toList();
      expect(markerLines.length, 1);
      final Map<String, Object?> parsed = Map<String, Object?>.from(
        jsonDecode(markerLines.single.substring(resultMarker.length + 1)) as Map,
      );
      expect(parsed['status'], 'succeeded');
      expect(parsed['serviceUrl'], 'https://demo-app-uc.a.run.app');
    });
  });
}
