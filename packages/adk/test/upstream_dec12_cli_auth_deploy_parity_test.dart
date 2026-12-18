import 'dart:convert';
import 'dart:io';

import 'package:adk/adk.dart';
import 'package:test/test.dart';

class _FakeRuntimesClient implements AgentEngineRuntimesClient {
  final List<(String, Map<String, Object?>)> updates =
      <(String, Map<String, Object?>)>[];

  @override
  Future<AgentEngineRuntimeInfo> create() async {
    return const AgentEngineRuntimeInfo(
      name: 'projects/p/locations/l/reasoningEngines/new-1',
    );
  }

  @override
  Future<void> delete({required String name}) async {}

  @override
  Future<List<AgentEngineRuntimeInfo>> list({String? filter}) async =>
      const <AgentEngineRuntimeInfo>[];

  @override
  Future<void> update({
    required String name,
    required Map<String, Object?> config,
  }) async {
    updates.add((name, config));
  }
}

Future<({int statusCode, Map<String, List<String>> headers, String body})>
_sendHttp(
  Uri uri, {
  String method = 'GET',
  Map<String, String> headers = const <String, String>{},
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest req = await client.openUrl(method, uri);
    headers.forEach(req.headers.set);
    final HttpClientResponse res = await req.close();
    final String body = await utf8.decoder.bind(res).join();
    final Map<String, List<String>> resHeaders = <String, List<String>>{};
    res.headers.forEach((String name, List<String> values) {
      resHeaders[name.toLowerCase()] = values;
    });
    return (statusCode: res.statusCode, headers: resHeaders, body: body);
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('Dec 12 Unit 4: ADK_API_TOKEN bearer auth middleware', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('adk_cli_bearer_test_');
      final Directory appDir = Directory('${tempDir.path}/sample_app');
      await appDir.create(recursive: true);
      await File('${appDir.path}/adk.json').writeAsString(
        jsonEncode(<String, Object?>{
          'appName': 'sample_app',
          'agentName': 'root_agent',
        }),
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'enforces Bearer token on protected HTTP/WS routes and allows public/OPTIONS',
      () async {
        final AdkApiServer server = AdkApiServer(
          agentsDir: tempDir.path,
          appName: 'sample_app',
          port: 0,
          environment: const <String, String>{'ADK_API_TOKEN': 'secret-token'},
        );
        final HttpServer bound = await server.start();
        addTearDown(server.stop);
        final Uri baseUri = Uri.parse('http://127.0.0.1:${bound.port}');

        // Public health & version routes bypass auth.
        final health = await _sendHttp(baseUri.resolve('/health'));
        expect(health.statusCode, HttpStatus.ok);

        final version = await _sendHttp(baseUri.resolve('/version'));
        expect(version.statusCode, HttpStatus.ok);

        // CORS preflight OPTIONS bypasses auth.
        final preflight = await _sendHttp(
          baseUri.resolve('/list-apps'),
          method: 'OPTIONS',
        );
        expect(preflight.statusCode, HttpStatus.ok);

        // Missing or wrong token returns 401 + WWW-Authenticate.
        final noAuth = await _sendHttp(baseUri.resolve('/list-apps'));
        expect(noAuth.statusCode, HttpStatus.unauthorized);
        expect(
          noAuth.headers['www-authenticate'],
          contains('Bearer realm="adk"'),
        );
        expect(
          jsonDecode(noAuth.body),
          <String, Object?>{'error': 'authentication required'},
        );

        final wrongAuth = await _sendHttp(
          baseUri.resolve('/list-apps'),
          headers: const <String, String>{
            'Authorization': 'Bearer wrong-token',
          },
        );
        expect(wrongAuth.statusCode, HttpStatus.unauthorized);

        // Valid case-insensitive Bearer scheme succeeds.
        final validAuth = await _sendHttp(
          baseUri.resolve('/list-apps'),
          headers: const <String, String>{
            'Authorization': 'bearer   secret-token',
          },
        );
        expect(validAuth.statusCode, HttpStatus.ok);

        // Unauthenticated WebSocket upgrade closes with 1008.
        final WebSocket ws = await WebSocket.connect(
          'ws://127.0.0.1:${bound.port}/run_live?app_name=sample_app&user_id=u1&session_id=s1',
        );
        await ws.drain<void>();
        expect(ws.closeCode, 1008);
      },
    );

    test(
      'exempts trigger routes only when a trigger verifier is configured',
      () async {
        final AdkApiServer withoutVerifier = AdkApiServer(
          agentsDir: tempDir.path,
          appName: 'sample_app',
          port: 0,
          triggerSources: const <String>['pubsub'],
          environment: const <String, String>{
            'ADK_API_TOKEN': 'secret-token',
            'ADK_ALLOW_UNAUTHENTICATED_TRIGGERS': '1',
          },
        );
        final HttpServer boundNoVerifier = await withoutVerifier.start();
        addTearDown(withoutVerifier.stop);

        final resNoVerifier = await _sendHttp(
          Uri.parse(
            'http://127.0.0.1:${boundNoVerifier.port}/apps/sample_app/trigger/pubsub',
          ),
          method: 'POST',
        );
        expect(resNoVerifier.statusCode, HttpStatus.unauthorized);

        final AdkApiServer withVerifier = AdkApiServer(
          agentsDir: tempDir.path,
          appName: 'sample_app',
          port: 0,
          triggerSources: const <String>['pubsub'],
          triggerOidcAudience: 'https://example.com',
          environment: const <String, String>{'ADK_API_TOKEN': 'secret-token'},
        );
        final HttpServer boundWithVerifier = await withVerifier.start();
        addTearDown(withVerifier.stop);

        final resWithVerifier = await _sendHttp(
          Uri.parse(
            'http://127.0.0.1:${boundWithVerifier.port}/apps/sample_app/trigger/pubsub',
          ),
          method: 'POST',
        );
        // Trigger route is reached (not rejected by bearer middleware as 401
        // with our JSON error); it proceeds to trigger OIDC verification.
        expect(
          resWithVerifier.headers['www-authenticate'],
          isNot(contains('Bearer realm="adk"')),
        );
      },
    );
  });

  group('Dec 12 Unit 4: Agent Engine deploy --otel_to_cloud env_vars', () {
    test('preserves config env_vars when otelToCloud is true', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'adk_deploy_otel_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final File configFile = File('${tempDir.path}/.agent_engine_config.json');
      await configFile.writeAsString(
        jsonEncode(<String, Object?>{
          'display_name': 'otel-agent',
          'env_vars': <String, Object?>{
            'CUSTOM_FLAG': 'enabled',
            'API_ENDPOINT': 'https://api.example.com',
          },
        }),
      );

      final _FakeRuntimesClient client = _FakeRuntimesClient();
      await deployToAgentEngine(
        client: client,
        agentFolder: tempDir.path,
        project: 'my-proj',
        region: 'us-central1',
        agentEngineConfigFile: configFile.path,
        otelToCloud: true,
        validateAgentImport: false,
      );

      expect(client.updates, hasLength(1));
      final Map<String, Object?> deployedConfig = client.updates.single.$2;
      final Map<String, Object?> envVars =
          deployedConfig['env_vars'] as Map<String, Object?>;
      expect(envVars['CUSTOM_FLAG'], 'enabled');
      expect(envVars['API_ENDPOINT'], 'https://api.example.com');
      expect(envVars['GOOGLE_CLOUD_AGENT_ENGINE_ENABLE_TELEMETRY'], 'true');
      expect(envVars['ADK_CAPTURE_MESSAGE_CONTENT_IN_SPANS'], 'false');
    });

    test('preserves config env_vars when apiKey is set and rejects non-object env_vars', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'adk_deploy_apikey_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final File configFile = File('${tempDir.path}/.agent_engine_config.json');
      await configFile.writeAsString(
        jsonEncode(<String, Object?>{
          'display_name': 'apikey-agent',
          'env_vars': <String, Object?>{
            'CUSTOM_FLAG': 'enabled',
            'GOOGLE_API_KEY': 'old-config-key',
          },
        }),
      );

      final _FakeRuntimesClient client = _FakeRuntimesClient();
      await deployToAgentEngine(
        client: client,
        agentFolder: tempDir.path,
        project: 'my-proj',
        region: 'us-central1',
        agentEngineConfigFile: configFile.path,
        apiKey: 'flag-key',
        validateAgentImport: false,
      );

      final Map<String, Object?> deployedConfig = client.updates.single.$2;
      final Map<String, Object?> envVars =
          deployedConfig['env_vars'] as Map<String, Object?>;
      expect(envVars['CUSTOM_FLAG'], 'enabled');
      expect(envVars['GOOGLE_GENAI_USE_ENTERPRISE'], '1');
      expect(envVars['GOOGLE_API_KEY'], 'flag-key');

      await configFile.writeAsString(
        jsonEncode(<String, Object?>{
          'display_name': 'bad-env-agent',
          'env_vars': <Object?>['not-an-object'],
        }),
      );
      await expectLater(
        () => deployToAgentEngine(
          client: client,
          agentFolder: tempDir.path,
          project: 'my-proj',
          region: 'us-central1',
          agentEngineConfigFile: configFile.path,
          apiKey: 'flag-key',
          validateAgentImport: false,
        ),
        throwsA(isA<AgentEngineDeployException>()),
      );
    });
  });
}
