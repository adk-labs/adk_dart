import 'dart:convert';
import 'dart:io';

import 'package:adk/adk.dart';
import 'package:adk/src/dev/cli.dart';
import 'package:test/test.dart';

class _ThrowInRunAgent extends BaseAgent {
  _ThrowInRunAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    throw StateError('boom in run');
  }
}

void main() {
  group('Unit 9 CLI & WebServer adk-python parity', () {
    test(
      'GoogleOidcVerifier validates bearer token, audience, and allowedEmails',
      () async {
        final GoogleOidcVerifier verifier = GoogleOidcVerifier(
          audience: 'https://example.com/trigger',
          allowedEmails: const <String>['sa@project.iam.gserviceaccount.com'],
          tokenVerifier: (String token, String audience) {
            if (token == 'bad-aud') {
              return <String, Object?>{'aud': 'https://wrong.example.com'};
            }
            if (token == 'wrong-email') {
              return <String, Object?>{
                'aud': audience,
                'email_verified': true,
                'email': 'other@project.iam.gserviceaccount.com',
              };
            }
            return <String, Object?>{
              'aud': audience,
              'email_verified': true,
              'email': 'sa@project.iam.gserviceaccount.com',
            };
          },
        );

        final DevProjectConfig project = const DevProjectConfig(
          appName: 'oidc_app',
          agentName: 'root_agent',
          description: 'OIDC test',
        );
        final DevAgentRuntime runtime = DevAgentRuntime(config: project);
        final HttpServer server = await startAdkDevWebServer(
          runtime: runtime,
          project: project,
          port: 0,
          triggerSources: const <String>['pubsub'],
          triggerAuthVerifier: verifier.call,
        );
        addTearDown(() async {
          await server.close(force: true);
          await runtime.runner.close();
        });

        final HttpClient client = HttpClient();
        addTearDown(() => client.close(force: true));

        Future<HttpClientResponse> postPubSub({String? authHeader}) async {
          final HttpClientRequest req = await client.postUrl(
            Uri.parse(
              'http://127.0.0.1:${server.port}/apps/oidc_app/trigger/pubsub',
            ),
          );
          req.headers.contentType = ContentType.json;
          if (authHeader != null) {
            req.headers.set(HttpHeaders.authorizationHeader, authHeader);
          }
          req.write(
            jsonEncode(<String, Object?>{
              'message': <String, Object?>{
                'data': base64Encode(utf8.encode('hello')),
                'messageId': 'msg-1',
              },
            }),
          );
          return req.close();
        }

        final HttpClientResponse noAuth = await postPubSub();
        expect(noAuth.statusCode, HttpStatus.unauthorized);
        await noAuth.drain<void>();

        final HttpClientResponse badAud = await postPubSub(
          authHeader: 'Bearer bad-aud',
        );
        expect(badAud.statusCode, HttpStatus.unauthorized);
        await badAud.drain<void>();

        final HttpClientResponse wrongEmail = await postPubSub(
          authHeader: 'Bearer wrong-email',
        );
        expect(wrongEmail.statusCode, HttpStatus.forbidden);
        await wrongEmail.drain<void>();

        final HttpClientResponse valid = await postPubSub(
          authHeader: 'Bearer good-token',
        );
        expect(valid.statusCode, HttpStatus.ok);
        await valid.drain<void>();
      },
    );

    test(
      'rejects trigger_oidc_service_accounts without trigger_oidc_audience in CLI and web_server',
      () async {
        expect(
          () => parseAdkCliArgs(<String>[
            'api_server',
            '--trigger_sources=pubsub',
            '--trigger_oidc_service_accounts=sa@example.com',
            '.',
          ]),
          throwsA(isA<CliUsageError>()),
        );

        final DevProjectConfig project = const DevProjectConfig(
          appName: 'oidc_err_app',
          agentName: 'root_agent',
          description: 'test',
        );
        final DevAgentRuntime runtime = DevAgentRuntime(config: project);
        addTearDown(() => runtime.runner.close());

        await expectLater(
          startAdkDevWebServer(
            runtime: runtime,
            project: project,
            port: 0,
            triggerSources: const <String>['pubsub'],
            triggerOidcServiceAccounts: const <String>['sa@example.com'],
          ),
          throwsArgumentError,
        );
      },
    );

    test(
      'gates dev-only endpoints and debug SQLite DB behind enableWebUi',
      () async {
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'unit9_dev_gating_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final DevProjectConfig project = const DevProjectConfig(
          appName: 'gate_app',
          agentName: 'root_agent',
          description: 'test',
        );
        final DevAgentRuntime runtime = DevAgentRuntime(config: project);
        final HttpServer server = await startAdkDevWebServer(
          runtime: runtime,
          project: project,
          agentsDir: tempDir.path,
          port: 0,
          enableWebUi: false,
        );
        addTearDown(() async {
          await server.close(force: true);
          await runtime.runner.close();
        });

        expect(
          File(
            '${tempDir.path}${Platform.pathSeparator}.adk${Platform.pathSeparator}debug_spans.db',
          ).existsSync(),
          isFalse,
        );

        final HttpClient client = HttpClient();
        addTearDown(() => client.close(force: true));

        for (final String path in const <String>[
          '/config/telemetry',
          '/debug/trace/ev1',
          '/dev/apps/gate_app/eval-sets',
          '/dev/apps/gate_app/eval-results',
          '/dev/apps/gate_app/metrics-info',
          '/dev/apps/gate_app/graph',
          '/dev/apps/gate_app/build_graph',
          '/dev/apps/gate_app/tests',
        ]) {
          final HttpClientRequest req = await client.getUrl(
            Uri.parse('http://127.0.0.1:${server.port}$path'),
          );
          final HttpClientResponse res = await req.close();
          expect(res.statusCode, HttpStatus.notFound, reason: 'Path: $path');
          await res.drain<void>();
        }
      },
    );

    test(
      'blocks DNS rebinding on HTTP and WebSocket /run_live and guards eval mutations',
      () async {
        final DevProjectConfig project = const DevProjectConfig(
          appName: 'sec_app',
          agentName: 'root_agent',
          description: 'test',
        );
        final DevAgentRuntime runtime = DevAgentRuntime(config: project);
        final HttpServer server = await startAdkDevWebServer(
          runtime: runtime,
          project: project,
          port: 0,
          enableWebUi: true,
        );
        addTearDown(() async {
          await server.close(force: true);
          await runtime.runner.close();
        });

        final HttpClient client = HttpClient();
        addTearDown(() => client.close(force: true));

        final HttpClientRequest badHostReq = await client.getUrl(
          Uri.parse('http://127.0.0.1:${server.port}/list-apps'),
        );
        badHostReq.headers.host = 'evil.example.com';
        final HttpClientResponse badHostRes = await badHostReq.close();
        expect(badHostRes.statusCode, HttpStatus.forbidden);
        expect(
          await utf8.decoder.bind(badHostRes).join(),
          'Forbidden: host not allowed',
        );

        final HttpClientRequest evalMutReq = await client.postUrl(
          Uri.parse('http://127.0.0.1:${server.port}/apps/sec_app/eval-sets'),
        );
        evalMutReq.headers.contentType = ContentType.json;
        evalMutReq.headers.set('origin', 'https://evil.example.com');
        evalMutReq.write(
          jsonEncode(<String, Object?>{'eval_set_id': 'bad_set'}),
        );
        final HttpClientResponse evalMutRes = await evalMutReq.close();
        expect(evalMutRes.statusCode, HttpStatus.forbidden);
        await evalMutRes.drain<void>();
      },
    );

    test(
      'AgentLoader throws AgentLoadError on invalid YAML and ArgumentError when missing',
      () async {
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'unit9_loader_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final Directory brokenDir = Directory(
          '${tempDir.path}${Platform.pathSeparator}broken_agent',
        )..createSync();
        File(
          '${brokenDir.path}${Platform.pathSeparator}root_agent.yaml',
        ).writeAsStringSync('invalid: [yaml');

        Directory(
          '${tempDir.path}${Platform.pathSeparator}empty_agent',
        ).createSync();

        final AgentLoader loader = AgentLoader(
          tempDir.path,
          enableDevProjectFallback: false,
        );

        expect(
          () => loader.loadAgent('broken_agent'),
          throwsA(isA<AgentLoadError>()),
        );
        expect(
          () => loader.loadAgent('empty_agent'),
          throwsA(isA<ArgumentError>()),
        );
        expect(loader.listAgents(), <String>['broken_agent']);
        expect(
          loader.isComputerUseAgent(SequentialAgent(name: 'seq')),
          isFalse,
        );
      },
    );

    test(
      'Artifact slash paths, latest version, Session filtering/validation/rewind, /run_sse error_details, CORS, and A2A',
      () async {
        final InMemorySessionService sessionService = InMemorySessionService();
        final InMemoryArtifactService artifactService =
            InMemoryArtifactService();
        final DevProjectConfig project = const DevProjectConfig(
          appName: 'parity_app',
          agentName: 'root_agent',
          description: 'test',
        );
        final Runner throwingRunner = Runner(
          appName: 'parity_app',
          agent: _ThrowInRunAgent(name: 'root_agent'),
          sessionService: sessionService,
          artifactService: artifactService,
        );
        final DevAgentRuntime runtime = DevAgentRuntime(
          config: project,
          runner: throwingRunner,
        );
        webServerSessionServiceTestingOverride = sessionService;
        webServerArtifactServiceTestingOverride = artifactService;
        addTearDown(() {
          webServerSessionServiceTestingOverride = null;
          webServerArtifactServiceTestingOverride = null;
        });

        final HttpServer server = await startAdkDevWebServer(
          runtime: runtime,
          project: project,
          port: 0,
          a2a: true,
          allowOrigins: const <String>['https://app.example.com'],
        );
        addTearDown(() async {
          await server.close(force: true);
          await runtime.runner.close();
        });

        final HttpClient client = HttpClient();
        addTearDown(() => client.close(force: true));

        // 1. Session creation with raw state dict + eval session filtering
        final HttpClientRequest createRaw = await client.postUrl(
          Uri.parse(
            'http://127.0.0.1:${server.port}/apps/parity_app/users/u1/sessions/s_raw',
          ),
        );
        createRaw.headers.contentType = ContentType.json;
        createRaw.write(jsonEncode(<String, Object?>{'foo': 'bar'}));
        final HttpClientResponse createRawRes = await createRaw.close();
        expect(createRawRes.statusCode, HttpStatus.ok);
        final Map<String, dynamic> createdJson =
            jsonDecode(await utf8.decoder.bind(createRawRes).join())
                as Map<String, dynamic>;
        expect((createdJson['state'] as Map)['foo'], 'bar');

        await sessionService.createSession(
          appName: 'parity_app',
          userId: 'u1',
          sessionId: 'adk-eval-session-123',
        );
        final HttpClientRequest listSessReq = await client.getUrl(
          Uri.parse(
            'http://127.0.0.1:${server.port}/apps/parity_app/users/u1/sessions',
          ),
        );
        final HttpClientResponse listSessRes = await listSessReq.close();
        expect(listSessRes.statusCode, HttpStatus.ok);
        final List<dynamic> listed =
            jsonDecode(await utf8.decoder.bind(listSessRes).join())
                as List<dynamic>;
        expect(listed.length, 1);
        expect((listed.first as Map)['id'], 's_raw');

        // 2. Artifact slash path + versions/latest + 422
        await artifactService.saveArtifact(
          appName: 'parity_app',
          userId: 'u1',
          sessionId: 's_raw',
          filename: 'dir/sub/note.txt',
          artifact: Part.text('hello artifact'),
        );
        final HttpClientRequest latestArtReq = await client.getUrl(
          Uri.parse(
            'http://127.0.0.1:${server.port}/apps/parity_app/users/u1/sessions/s_raw/artifacts/dir/sub/note.txt/versions/latest',
          ),
        );
        final HttpClientResponse latestArtRes = await latestArtReq.close();
        expect(latestArtRes.statusCode, HttpStatus.ok);
        await latestArtRes.drain<void>();

        final HttpClientRequest badArtReq = await client.getUrl(
          Uri.parse(
            'http://127.0.0.1:${server.port}/apps/parity_app/users/u1/sessions/s_raw/artifacts/dir/sub/note.txt/versions/abc',
          ),
        );
        final HttpClientResponse badArtRes = await badArtReq.close();
        expect(badArtRes.statusCode, HttpStatus.unprocessableEntity);
        await badArtRes.drain<void>();

        // 3. Rewind missing invocation -> 404
        final HttpClientRequest rewindReq = await client.postUrl(
          Uri.parse(
            'http://127.0.0.1:${server.port}/apps/parity_app/users/u1/sessions/s_raw/rewind',
          ),
        );
        rewindReq.headers.contentType = ContentType.json;
        rewindReq.write(
          jsonEncode(<String, Object?>{'rewind_before_invocation_id': 'inv_x'}),
        );
        final HttpClientResponse rewindRes = await rewindReq.close();
        expect(rewindRes.statusCode, HttpStatus.notFound);
        await rewindRes.drain<void>();

        // 4. /run_sse emits error_details
        final HttpClientRequest sseReq = await client.postUrl(
          Uri.parse('http://127.0.0.1:${server.port}/run_sse'),
        );
        sseReq.headers.contentType = ContentType.json;
        sseReq.write(
          jsonEncode(<String, Object?>{
            'app_name': 'parity_app',
            'user_id': 'u1',
            'session_id': 's_raw',
            'new_message': <String, Object?>{
              'role': 'user',
              'parts': <Object?>[
                <String, Object?>{'text': 'hi'},
              ],
            },
          }),
        );
        final HttpClientResponse sseRes = await sseReq.close();
        final String sseBody = await utf8.decoder.bind(sseRes).join();
        expect(sseBody, contains('error_details'));
        expect(sseBody, contains('error_type'));

        // 5. CORS headers for matched non-wildcard origin include PUT & credentials
        final HttpClientRequest corsReq = await client.getUrl(
          Uri.parse('http://127.0.0.1:${server.port}/health'),
        );
        corsReq.headers.set('origin', 'https://app.example.com');
        corsReq.headers.set('access-control-request-headers', 'X-Custom');
        final HttpClientResponse corsRes = await corsReq.close();
        expect(
          corsRes.headers.value('access-control-allow-credentials'),
          'true',
        );
        expect(corsRes.headers.value('access-control-allow-methods'), contains('PUT'));
        expect(
          corsRes.headers.value('access-control-allow-headers'),
          'X-Custom',
        );
        await corsRes.drain<void>();

        // 6. A2A /.well-known/agent-card.json
        final HttpClientRequest cardReq = await client.getUrl(
          Uri.parse('http://127.0.0.1:${server.port}/.well-known/agent-card.json'),
        );
        final HttpClientResponse cardRes = await cardReq.close();
        expect(cardRes.statusCode, HttpStatus.ok);
        await cardRes.drain<void>();
      },
    );

    test(
      'CLI flags, regex allow_origins, createDevProject .gitignore, and validateAgentName',
      () async {
        final ParsedAdkCommand parsed = parseAdkCliArgs(<String>[
          'web',
          '--allow_origins=regex:https://example\\.(com|org){1,2}',
          '.',
        ]);
        expect(parsed.maxLlmCalls, isNull);
        expect(parsed.allowOrigins, <String>[
          r'regex:https://example\.(com|org){1,2}',
        ]);

        final Directory tempDir = await Directory.systemTemp.createTemp(
          'unit9_create_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final String projPath =
            '${tempDir.path}${Platform.pathSeparator}my_created_app';
        await createDevProject(projectDirPath: projPath);
        final File gitignore = File(
          '$projPath${Platform.pathSeparator}.gitignore',
        );
        expect(gitignore.existsSync(), isTrue);
        expect(gitignore.readAsStringSync(), '.env\n.adk/\n');

        expect(() => validateAgentName('_bad'), throwsArgumentError);
        expect(() => validateAgentName('user'), throwsArgumentError);
        expect(() => validateAgentName('valid_agent_1'), returnsNormally);
      },
    );
  });
}
