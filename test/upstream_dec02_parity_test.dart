import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/tools/environment/daytona_environment.dart'
    as tools_daytona;
import 'package:test/test.dart';

class _TwoImageModel extends BaseLlm {
  _TwoImageModel(this._parts) : super(model: 'gemini-2.5-flash');

  final List<Part> _parts;
  int calls = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    calls += 1;
    if (calls == 1) {
      yield LlmResponse(
        content: Content(role: 'model', parts: _parts),
        turnComplete: true,
      );
      return;
    }
    yield LlmResponse(
      content: Content.modelText('done'),
      turnComplete: true,
    );
  }
}

void main() {
  group('Upstream 2026-12-02 parity', () {
    group('Code execution image artifact naming (3b4c72e99)', () {
      test(
        'saves multiple unnamed images in one BuiltInCodeExecutor response as distinct artifacts',
        () async {
          final InMemoryArtifactService artifactService =
              InMemoryArtifactService();
          final InMemorySessionService sessionService =
              InMemorySessionService();
          final Session session = await sessionService.createSession(
            appName: 'app',
            userId: 'u1',
          );
          final LlmAgent agent = LlmAgent(
            name: 'coder',
            model: _TwoImageModel(<Part>[
              Part.fromInlineData(
                mimeType: 'image/png',
                data: utf8.encode('png1'),
              ),
              Part.fromInlineData(
                mimeType: 'image/png',
                data: utf8.encode('png2'),
              ),
            ]),
            codeExecutor: BuiltInCodeExecutor(),
          );
          final Runner runner = Runner(
            appName: 'app',
            agent: agent,
            sessionService: sessionService,
            artifactService: artifactService,
          );

          final List<Event> events = await runner
              .runAsync(
                userId: 'u1',
                sessionId: session.id,
                newMessage: Content.userText('plot two charts'),
              )
              .toList();

          final Map<String, int> savedDelta = <String, int>{};
          for (final Event event in events) {
            savedDelta.addAll(event.actions.artifactDelta);
          }
          expect(savedDelta.keys, hasLength(2));
          for (final int version in savedDelta.values) {
            expect(version, 0);
          }

          final List<String> keys = await artifactService.listArtifactKeys(
            appName: 'app',
            userId: 'u1',
            sessionId: session.id,
          );
          expect(keys, hasLength(2));
          final List<String> sortedKeys = List<String>.from(keys)..sort();
          expect(sortedKeys[1], '${sortedKeys[0].replaceAll('.png', '')}_1.png');
        },
      );

      test(
        'numbers colliding displayNames before extension and handles extensionless/dotfile names',
        () async {
          final InMemoryArtifactService artifactService =
              InMemoryArtifactService();
          final InMemorySessionService sessionService =
              InMemorySessionService();
          final Session session = await sessionService.createSession(
            appName: 'app',
            userId: 'u1',
          );
          final LlmAgent agent = LlmAgent(
            name: 'coder',
            model: _TwoImageModel(<Part>[
              Part.fromInlineData(
                mimeType: 'image/png',
                data: utf8.encode('c0'),
                displayName: 'chart.png',
              ),
              Part.fromInlineData(
                mimeType: 'image/png',
                data: utf8.encode('c1'),
                displayName: 'chart.png',
              ),
              Part.fromInlineData(
                mimeType: 'image/png',
                data: utf8.encode('c2'),
                displayName: 'chart.png',
              ),
              Part.fromInlineData(
                mimeType: 'image/png',
                data: utf8.encode('p0'),
                displayName: 'plot',
              ),
              Part.fromInlineData(
                mimeType: 'image/png',
                data: utf8.encode('p1'),
                displayName: 'plot',
              ),
              Part.fromInlineData(
                mimeType: 'image/png',
                data: utf8.encode('h0'),
                displayName: '.hidden',
              ),
              Part.fromInlineData(
                mimeType: 'image/png',
                data: utf8.encode('h1'),
                displayName: '.hidden',
              ),
            ]),
            codeExecutor: BuiltInCodeExecutor(),
          );
          final Runner runner = Runner(
            appName: 'app',
            agent: agent,
            sessionService: sessionService,
            artifactService: artifactService,
          );

          final List<Event> events = await runner
              .runAsync(
                userId: 'u1',
                sessionId: session.id,
                newMessage: Content.userText('plot'),
              )
              .toList();

          final Map<String, int> savedDelta = <String, int>{};
          for (final Event event in events) {
            savedDelta.addAll(event.actions.artifactDelta);
          }
          expect(savedDelta, <String, int>{
            'chart.png': 0,
            'chart_1.png': 0,
            'chart_2.png': 0,
            'plot': 0,
            'plot_1': 0,
            '.hidden': 0,
            '.hidden_1': 0,
          });
        },
      );
    });

    group('EventarcToolset & EventarcToolConfig stable promotion (e35763142)', () {
      test('feature registry marks eventarcToolConfig and eventarcToolset stable', () {
        expect(
          getFeatureConfig(FeatureName.eventarcToolConfig)?.stage,
          FeatureStage.stable,
        );
        expect(
          getFeatureConfig(FeatureName.eventarcToolConfig)?.defaultOn,
          isTrue,
        );
        expect(
          getFeatureConfig(FeatureName.eventarcToolset)?.stage,
          FeatureStage.stable,
        );
        expect(
          getFeatureConfig(FeatureName.eventarcToolset)?.defaultOn,
          isTrue,
        );
      });

      test('EventarcToolset and EventarcToolConfig work even when feature override is disabled', () async {
        overrideFeatureEnabled(FeatureName.eventarcToolset, false);
        overrideFeatureEnabled(FeatureName.eventarcToolConfig, false);
        addTearDown(() {
          overrideFeatureEnabled(FeatureName.eventarcToolset, true);
          overrideFeatureEnabled(FeatureName.eventarcToolConfig, true);
        });

        const EventarcToolConfig config = EventarcToolConfig(
          projectId: 'proj-1',
        );
        final EventarcToolset toolset = EventarcToolset(toolConfig: config);
        final List<BaseTool> tools = await toolset.getTools();
        expect(tools, isNotEmpty);
        expect(tools.first.name, 'publish_message');
      });
    });

    group('Remote sandbox path escape rejection (b72f46698)', () {
      test('resolveSandboxPath normalizes valid paths and rejects escapes', () {
        expect(
          resolveSandboxPath('sub/../file.txt', workspaceRoot: '/workspace'),
          '/workspace/file.txt',
        );
        expect(
          resolveSandboxPath('.', workspaceRoot: '/workspace'),
          '/workspace',
        );
        expect(
          resolveSandboxPath('/etc/hosts', workspaceRoot: '/workspace'),
          '/etc/hosts',
        );
        expect(
          resolveSandboxPath('//etc/hosts', workspaceRoot: '/workspace'),
          '/etc/hosts',
        );
        expect(
          resolveSandboxPath('/workspace2/file.txt', workspaceRoot: '/workspace'),
          '/workspace2/file.txt',
        );

        for (final String escaping in <String>[
          '../etc/passwd',
          'sub/../../etc/passwd',
          '/workspace/../../etc/passwd',
          '//workspace/../../etc/passwd',
        ]) {
          expect(
            () => resolveSandboxPath(escaping, workspaceRoot: '/workspace'),
            throwsArgumentError,
            reason: 'Expected $escaping to be rejected',
          );
        }
      });

      test('uninitialized remote environments reject escaping paths before sandbox I/O', () async {
        final DaytonaEnvironment daytona = DaytonaEnvironment(
          apiKey: 'test-key',
          workingDir: Directory('/workspace'),
        );
        final tools_daytona.DaytonaEnvironment toolsDaytona =
            tools_daytona.DaytonaEnvironment(
              apiKey: 'test-key',
              workingDir: Directory('/workspace'),
            );
        final E2BEnvironment e2b = E2BEnvironment(
          apiKey: 'test-key',
          workingDir: Directory('/workspace'),
        );
        final OpenSandboxEnvironment opensandbox = OpenSandboxEnvironment(
          workingDir: Directory('/workspace'),
        );
        final AgentEngineEnvironment vmaas = AgentEngineEnvironment(
          agentEngineResourceName:
              'projects/p/locations/l/reasoningEngines/1/sandboxes/s',
          workingDir: Directory('/workspace'),
        );

        for (final BaseEnvironment env in <BaseEnvironment>[
          daytona,
          toolsDaytona,
          e2b,
          opensandbox,
          vmaas,
        ]) {
          await expectLater(
            env.readFile('../etc/passwd'),
            throwsArgumentError,
          );
          await expectLater(
            env.readFileStream('//workspace/../../etc/passwd').toList(),
            throwsArgumentError,
          );
          await expectLater(
            env.writeFile('../escape.txt', 'data'),
            throwsArgumentError,
          );
        }
      });

      test('EditFileTool returns error map instead of throwing on escaping path', () async {
        final DaytonaEnvironment daytona = DaytonaEnvironment(
          apiKey: 'test-key',
          workingDir: Directory('/workspace'),
        );
        final EditFileTool tool = EditFileTool(daytona);
        final InMemorySessionService sessionService = InMemorySessionService();
        final Session session = await sessionService.createSession(
          appName: 'app',
          userId: 'u1',
        );
        final ToolContext toolContext = ToolContext(
          InvocationContext(
            sessionService: sessionService,
            invocationId: 'inv-1',
            agent: LlmAgent(name: 'a', model: _TwoImageModel(const <Part>[])),
            session: session,
          ),
        );

        final Object? result = await tool.run(
          args: <String, dynamic>{
            'path': '../etc/passwd',
            'old_string': 'a',
            'new_string': 'b',
          },
          toolContext: toolContext,
        );
        expect(result, isA<Map<String, Object?>>());
        final Map<String, Object?> map = result as Map<String, Object?>;
        expect(map['status'], 'error');
        expect('${map['error']}', contains('Path escapes working directory'));
      });
    });

    group('Auth & OpenAPI tool validation fixes (5a3f7931c)', () {
      test('credential services reject empty credentialKey on save and return null on load', () async {
        final InMemorySessionService sessionService = InMemorySessionService();
        final Session session = await sessionService.createSession(
          appName: 'app',
          userId: 'u1',
        );
        final CallbackContext ctx = CallbackContext(
          InvocationContext(
            sessionService: sessionService,
            invocationId: 'inv-1',
            agent: LlmAgent(name: 'a', model: _TwoImageModel(const <Part>[])),
            session: session,
          ),
        );
        final AuthConfig emptyKeyConfig = AuthConfig(
          authScheme: jsonEncode(const <String, Object?>{'type': 'apiKey'}),
          credentialKey: '',
          exchangedAuthCredential: AuthCredential(
            authType: AuthCredentialType.apiKey,
            apiKey: 'secret',
          ),
        );

        final InMemoryCredentialService memSvc = InMemoryCredentialService();
        expect(await memSvc.loadCredential(emptyKeyConfig, ctx), isNull);
        await expectLater(
          memSvc.saveCredential(emptyKeyConfig, ctx),
          throwsArgumentError,
        );

        final SessionStateCredentialService stateSvc =
            SessionStateCredentialService();
        expect(await stateSvc.loadCredential(emptyKeyConfig, ctx), isNull);
        await expectLater(
          stateSvc.saveCredential(emptyKeyConfig, ctx),
          throwsArgumentError,
        );
      });

      test('RestApiTool and IntegrationConnectorTool parse JSON string auth and reject non-object JSON', () {
        final RestApiTool tool = RestApiTool(
          name: 'op',
          description: 'desc',
          endpoint: OperationEndpoint(
            baseUrl: 'https://example.com',
            path: '/items',
            method: 'POST',
          ),
          operation: <String, Object?>{'operationId': 'items.create'},
          authScheme: '',
          authCredential: '',
        );
        expect(tool.authScheme, isNull);
        expect(tool.authCredential, isNull);

        tool.configureAuthScheme(
          jsonEncode(<String, Object?>{
            'type': 'apiKey',
            'in': 'header',
            'name': 'X-API-Key',
          }),
        );
        expect(tool.authScheme, isA<SecurityScheme>());
        tool.configureAuthScheme('');
        expect(tool.authScheme, isNull);

        expect(() => tool.configureAuthScheme('[]'), throwsArgumentError);

        final IntegrationConnectorTool connector = IntegrationConnectorTool(
          name: 'conn',
          description: 'desc',
          connectionName: 'c',
          connectionHost: 'h',
          connectionServiceName: 's',
          restApiTool: tool,
          authScheme: jsonEncode(<String, Object?>{
            'type': 'http',
            'scheme': 'bearer',
          }),
          authCredential: jsonEncode(<String, Object?>{
            'authType': 'apiKey',
            'apiKey': 'abc',
          }),
        );
        expect(connector.authScheme, isA<SecurityScheme>());
        expect(connector.authCredential?.apiKey, 'abc');

        final IntegrationConnectorTool emptyConnector =
            IntegrationConnectorTool(
              name: 'conn_empty',
              description: 'desc',
              connectionName: 'c',
              connectionHost: 'h',
              connectionServiceName: 's',
              restApiTool: tool,
              authScheme: '',
              authCredential: '',
            );
        expect(emptyConnector.authScheme, isNull);
        expect(emptyConnector.authCredential, isNull);
      });

      test('RestApiTool rejects unresolved \$ref requestBody and handles schema-less requestBody', () {
        final RestApiTool refBodyTool = RestApiTool(
          name: 'ref_body',
          description: 'desc',
          endpoint: OperationEndpoint(
            baseUrl: 'https://example.com',
            path: '/items',
            method: 'POST',
          ),
          operation: <String, Object?>{
            'operationId': 'items.ref',
            'requestBody': <String, Object?>{r'$ref': '#/components/requestBodies/Foo'},
          },
          shouldParseOperation: false,
        );
        expect(
          () => refBodyTool.prepareRequestParams(
            const <ApiParameter>[],
            const <String, Object?>{},
          ),
          throwsArgumentError,
        );

        final RestApiTool schemalessBodyTool = RestApiTool(
          name: 'schemaless',
          description: 'desc',
          endpoint: OperationEndpoint(
            baseUrl: 'https://example.com',
            path: '/items',
            method: 'POST',
          ),
          operation: <String, Object?>{
            'operationId': 'items.schemaless',
            'requestBody': <String, Object?>{
              'content': <String, Object?>{
                'application/json': <String, Object?>{},
              },
            },
          },
          shouldParseOperation: false,
        );
        final Map<String, Object?> prepared = schemalessBodyTool
            .prepareRequestParams(
              <ApiParameter>[
                ApiParameter(
                  originalName: 'body',
                  paramLocation: 'body',
                  paramSchema: <String, Object?>{'type': 'object'},
                  pyName: 'body',
                ),
              ],
              <String, Object?>{
                'body': <String, Object?>{'hello': 'world'},
              },
            );
        expect(prepared['json'], <String, Object?>{'hello': 'world'});
      });
    });
  });
}
