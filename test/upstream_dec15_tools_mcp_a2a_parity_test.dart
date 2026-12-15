import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:archive/archive.dart';
import 'package:test/test.dart';

List<int> _buildDocxBytes(String documentXml) {
  final Archive archive = Archive();
  final List<int> bytes = utf8.encode(documentXml);
  archive.addFile(ArchiveFile('word/document.xml', bytes.length, bytes));
  return ZipEncoder().encode(archive);
}

class _FakeContainerClient implements ContainerRuntimeClient {
  _FakeContainerClient(this.exitCode);

  final int exitCode;

  @override
  Future<void> buildImage({
    required String dockerPath,
    required String imageTag,
  }) async {}

  @override
  Future<String> startContainer({
    required String imageTag,
    bool networkEnabled = false,
  }) async => 'container-1';

  @override
  Future<DockerExecResult> exec({
    required String containerId,
    required List<String> command,
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    List<int>? stdinBytes,
  }) async {
    if (command.isNotEmpty && command.first == 'which') {
      return DockerExecResult(
        exitCode: 0,
        stdout: '/usr/bin/python3',
        stderr: '',
      );
    }
    return DockerExecResult(
      exitCode: exitCode,
      stdout: '',
      stderr: '',
    );
  }

  @override
  Future<void> stopContainer({required String containerId}) async {}

  @override
  Future<bool> isAvailable() async => true;
}

class _EchoAgent extends BaseAgent {
  _EchoAgent({required super.name, super.description = 'Echo desc'});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      content: Content.modelText('ok:$name'),
    );
  }
}

class _RecordingPlugin extends BasePlugin {
  _RecordingPlugin(this.log) : super(name: 'recording_plugin');
  final List<String> log;

  @override
  Future<Content?> beforeAgentCallback({
    required BaseAgent agent,
    required CallbackContext callbackContext,
  }) async {
    log.add(agent.name);
    return null;
  }
}

void main() {
  group('Unit 3 upstream parity (2026.12.15)', () {
    test(
      'asSafePartForLlm keeps DOCX paragraphs whole across p-prefixed XML tags and unclosed tags',
      () {
        const String xml =
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
            '<w:body>'
            '<w:p w:rsidR="001"><w:pPr><w:jc w:val="left"/></w:pPr>'
            '<w:r><w:t>Hello </w:t></w:r>'
            '<w:proofErr w:type="spellStart"/>'
            '<w:r><w:t>wrld</w:t></w:r>'
            '<w:proofErr w:type="spellEnd"/>'
            '<w:permStart w:id="1"/>'
            '<w:r><w:t>!</w:t></w:r>'
            '</w:p>'
            '<w:p><w:r><w:t>Name</w:t></w:r><w:ptab/><w:r><w:t>Date</w:t></w:r></w:p>'
            '<w:p/>'
            '<w:p><w:r><w:t>Third</w:t></w:r></w:p>'
            '</w:body></w:document>';
        final Part result = asSafePartForLlm(
          Part.fromInlineData(
            mimeType:
                'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
            data: _buildDocxBytes(xml),
          ),
          'sample.docx',
        );
        expect(
          result.text,
          'Hello wrld!\nNameDate\nThird',
        );

        // Malformed unclosed tags must finish quickly without O(n^2) hang.
        final String malformed =
            '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
            '<w:body>${'<w:p ' * 400}${'<w:t ' * 400}<w:p><w:r><w:t>ok</w:t></w:r></w:p></w:body></w:document>';
        final Part malformedRes = asSafePartForLlm(
          Part.fromInlineData(
            mimeType:
                'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
            data: _buildDocxBytes(malformed),
          ),
          'malformed.docx',
        );
        expect(malformedRes.text, 'ok');
      },
    );

    test(
      'ContainerCodeExecutor reports nonzero exit codes with empty stderr as errors',
      () async {
        final ContainerCodeExecutor failExecutor = ContainerCodeExecutor(
          image: 'python:3.12-slim',
          runtimeClient: _FakeContainerClient(7),
        );
        final CodeExecutionResult failRes = await failExecutor.execute(
          CodeExecutionRequest(command: 'exit 7'),
        );
        expect(failRes.exitCode, 7);
        expect(failRes.stderr, 'Code execution exited with status 7.');

        final Part part = CodeExecutionUtils.buildCodeExecutionResultPart(
          failRes,
        );
        expect(
          (part.codeExecutionResult as Map<String, Object?>)['outcome'],
          'OUTCOME_FAILED',
        );

        final ContainerCodeExecutor okExecutor = ContainerCodeExecutor(
          image: 'python:3.12-slim',
          runtimeClient: _FakeContainerClient(0),
        );
        final CodeExecutionResult okRes = await okExecutor.execute(
          CodeExecutionRequest(command: 'exit 0'),
        );
        expect(okRes.stderr, isEmpty);
      },
    );

    test(
      'buildMcpRunner and AdkAgentMcpServer support App and run App plugins',
      () async {
        final List<String> pluginLog = <String>[];
        final _EchoAgent rootAgent = _EchoAgent(
          name: 'inner_agent',
          description: 'Inner agent desc',
        );
        final App app = App(
          name: 'my_app',
          rootAgent: rootAgent,
          plugins: <BasePlugin>[_RecordingPlugin(pluginLog)],
        );

        final Runner r = buildMcpRunner(app);
        expect(r.app, same(app));
        expect(r.appName, 'my_app');
        expect(r.agent, same(rootAgent));
        expect(() => buildMcpRunner('invalid'), throwsArgumentError);

        final AdkAgentMcpServer serverFromAppParam = AdkAgentMcpServer(
          app: app,
        );
        expect(serverFromAppParam.name, 'my_app');
        expect(serverFromAppParam.agent, same(rootAgent));
        expect(serverFromAppParam.app, same(app));
        expect(
          serverFromAppParam.getToolDescriptor()['description'],
          'Inner agent desc',
        );

        final List<McpContentBlock> blocks = await serverFromAppParam.runAgent(
          request: 'hello',
        );
        expect(blocks.map((McpContentBlock b) => b.text), <String?>[
          'ok:inner_agent',
        ]);
        expect(pluginLog, <String>['inner_agent']);

        final AdkAgentMcpServer serverFromAgentArg = AdkAgentMcpServer(
          agent: app,
          name: 'custom_name',
        );
        expect(serverFromAgentArg.name, 'custom_name');
        expect(serverFromAgentArg.app, same(app));

        expect(
          () => AdkAgentMcpServer(agent: rootAgent, app: app),
          throwsArgumentError,
        );
        expect(() => AdkAgentMcpServer(), throwsArgumentError);
        expect(() => AdkAgentMcpServer(agent: 123), throwsArgumentError);
      },
    );

    test(
      'validateProjectId, getApiEndpoint, askDataInsights, and data_agent_tool reject invalid resource names and locations',
      () async {
        expect(() => validateProjectId('my-proj'), returnsNormally);
        expect(() => validateProjectId('example.com:my-proj'), returnsNormally);
        expect(() => validateProjectId('proj/../other'), throwsArgumentError);
        expect(() => validateProjectId('proj?x=1'), throwsArgumentError);
        expect(() => validateProjectId('nodot:proj'), throwsArgumentError);

        expect(
          getApiEndpoint(
            'us-central1',
            'https://{location}-ai.googleapis.com',
            'https://{location}-ai.mtls.googleapis.com',
          ),
          'https://us-central1-ai.googleapis.com',
        );
        expect(
          getApiEndpoint('', 'https://ai.googleapis.com', ''),
          'https://ai.googleapis.com',
        );
        expect(
          () => getApiEndpoint(
            'us-central1.evil.com#',
            'https://{location}-ai.googleapis.com',
            '',
          ),
          throwsArgumentError,
        );
        expect(
          () => getApiEndpoint(
            'us_central1',
            'https://{location}-ai.googleapis.com',
            '',
          ),
          throwsArgumentError,
        );

        final Map<String, Object?> insightsErr = await askDataInsights(
          projectId: 'proj/../bad',
          userQueryWithContext: 'count rows',
        );
        expect(insightsErr['status'], 'ERROR');

        final Map<String, Object?> listErr = await listAccessibleDataAgents(
          projectId: 'proj/bad',
          credentials: 'token',
        );
        expect(listErr['status'], 'ERROR');

        final Map<String, Object?> locErr = await listAccessibleDataAgents(
          projectId: 'example.com:my-proj',
          location: 'us_central1',
          credentials: 'token',
        );
        expect(locErr['status'], 'ERROR');

        final Map<String, Object?> askErr = await askDataAgent(
          dataAgentName: 'projects/p/locations/us.evil/dataAgents/a1',
          query: 'hi',
          credentials: 'token',
          toolContext: ToolContext(
            InvocationContext(
              sessionService: InMemorySessionService(),
              invocationId: 'inv',
              agent: _EchoAgent(name: 'a'),
              session: Session(id: 's', appName: 'a', userId: 'u'),
            ),
          ),
        );
        expect(askErr['status'], 'ERROR');
      },
    );

    test(
      'RemoteA2aAgent default HTTP client does not persist Set-Cookie across invocations',
      () async {
        final List<String?> seenRpcCookies = <String?>[];
        final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => server.close(force: true));

        final String baseUrl = 'http://127.0.0.1:${server.port}';
        server.listen((HttpRequest req) async {
          if (req.uri.path == '/.well-known/agent-card.json') {
            req.response.statusCode = 200;
            req.response.headers.set('Set-Cookie', 'card_cookie=1; Path=/');
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode(<String, Object?>{
                'name': 'remote_agent',
                'description': 'Remote',
                'url': '$baseUrl/a2a',
                'version': '1.0.0',
                'capabilities': <String, Object?>{},
                'defaultInputModes': <String>['text'],
                'defaultOutputModes': <String>['text'],
                'skills': <Object?>[],
              }),
            );
            await req.response.close();
            return;
          }
          seenRpcCookies.add(req.headers.value('cookie'));
          req.response.statusCode = 200;
          req.response.headers.set('Set-Cookie', 'rpc_cookie=secret; Path=/');
          req.response.headers.contentType = ContentType.json;
          final Map<String, Object?> body =
              jsonDecode(await utf8.decoder.bind(req).join())
                  as Map<String, Object?>;
          req.response.write(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': body['id'],
              'result': <String, Object?>{
                'kind': 'message',
                'messageId': 'm1',
                'role': 'agent',
                'parts': <Map<String, Object?>>[
                  <String, Object?>{'kind': 'text', 'text': 'pong'},
                ],
              },
            }),
          );
          await req.response.close();
        });

        final RemoteA2aAgent agent = RemoteA2aAgent(
          name: 'remote_agent',
          agentCard: '$baseUrl/.well-known/agent-card.json',
        );
        final InMemorySessionService sessionService = InMemorySessionService();
        final Session session = await sessionService.createSession(
          appName: 'app',
          userId: 'user',
        );
        final Runner runner = Runner(
          appName: 'app',
          agent: agent,
          sessionService: sessionService,
        );

        await runner
            .runAsync(
              userId: 'user',
              sessionId: session.id,
              newMessage: Content.userText('one'),
            )
            .drain<void>();
        await runner
            .runAsync(
              userId: 'user',
              sessionId: session.id,
              newMessage: Content.userText('two'),
            )
            .drain<void>();

        expect(seenRpcCookies, <String?>[null, null]);
      },
    );
  });
}
