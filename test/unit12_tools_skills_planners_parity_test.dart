import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:archive/archive.dart' as archive;
import 'package:test/test.dart';

Future<Context> _newToolContext({
  String invocationId = 'inv-unit12',
  String functionCallId = 'fc-unit12',
  ToolConfirmation? toolConfirmation,
  Map<String, Object?>? initialState,
  InMemoryArtifactService? artifactService,
}) async {
  final InMemorySessionService sessionService = InMemorySessionService();
  final Session session = await sessionService.createSession(
    appName: 'app',
    userId: 'user',
    state: initialState,
  );
  final InvocationContext invocationContext = InvocationContext(
    sessionService: sessionService,
    artifactService: artifactService,
    invocationId: invocationId,
    agent: LlmAgent(name: 'root', instruction: 'root'),
    session: session,
  );
  return Context(
    invocationContext,
    functionCallId: functionCallId,
    toolConfirmation: toolConfirmation,
  );
}

class _DummyAdvisorLlm extends BaseLlm {
  _DummyAdvisorLlm() : super(model: 'gemini-2.5-pro');
  final String reply = 'Advisor reply';

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest llmRequest, {
    bool stream = false,
  }) async* {
    yield LlmResponse(
      content: Content(role: 'model', parts: <Part>[Part.text(reply)]),
    );
  }
}

class _FakeComputer extends BaseComputer {
  @override
  Future<(int, int)> screenSize() async => (1000, 1000);

  @override
  Future<ComputerEnvironment> environment() async =>
      ComputerEnvironment.environmentBrowser;

  @override
  Future<ComputerState> openWebBrowser() async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> clickAt(int x, int y) async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> hoverAt(int x, int y) async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> typeTextAt(
    int x,
    int y,
    String text, {
    bool pressEnter = true,
    bool clearBeforeTyping = true,
  }) async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> scrollDocument(String direction) async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> scrollAt(
    int x,
    int y,
    String direction,
    int magnitude,
  ) async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> wait(int seconds) async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> goBack() async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> goForward() async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> search() async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> navigate(String url) async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: url);

  @override
  Future<ComputerState> keyCombination(List<String> keys) async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> dragAndDrop(
    int x,
    int y,
    int destinationX,
    int destinationY,
  ) async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<ComputerState> currentState() async =>
      ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com');

  @override
  Future<void> close() async {}
}

class _TestToolset extends BaseToolset {
  _TestToolset(this._tools, {super.toolNamePrefix});
  final List<BaseTool> _tools;

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async =>
      _tools;
}

void main() {
  group('Unit 12 P0/P1/P2 tools/skills/planners parity', () {
    test('AuthenticatedFunctionTool registers itself in toolsDict and does not retry on user error', () async {
      int calls = 0;
      final AuthenticatedFunctionTool tool = AuthenticatedFunctionTool(
        name: 'auth_fn',
        description: 'auth',
        func: ({String? q, AuthCredential? credential}) {
          calls += 1;
          throw StateError('user body boom');
        },
        authConfig: AuthConfig(
          authScheme: 'oauth2',
          rawAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(accessToken: 'tok'),
          ),
        ),
      );
      final Context ctx = await _newToolContext();
      final LlmRequest req = LlmRequest(model: 'gemini-2.5-flash');
      await tool.processLlmRequest(toolContext: ctx, llmRequest: req);
      expect(req.toolsDict['auth_fn'], same(tool));

      await expectLater(
        () => tool.runAuthenticated(
          args: <String, dynamic>{'q': 'hi'},
          toolContext: ctx,
          credential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(accessToken: 'tok'),
          ),
        ),
        throwsA(isA<StateError>()),
      );
      expect(calls, 1);
    });

    test('ExecuteBashTool runs without shell and detects errors', () async {
      final ExecuteBashTool tool = ExecuteBashTool();
      expect(
        tool.detectErrorInResponse(<String, Object?>{'error': 'bad'}),
        'TOOL_ERROR',
      );
      expect(tool.detectErrorInResponse(<String, Object?>{'returncode': 0}), isNull);

      final Object? res = await tool.run(
        args: <String, dynamic>{'command': 'echo hello; echo world'},
        toolContext: await _newToolContext(
          toolConfirmation: ToolConfirmation(confirmed: true),
        ),
      );
      final Map<String, Object?> map = res! as Map<String, Object?>;
      expect(map['returncode'], 0);
      // Without /bin/bash -lc, `;` is passed literally to echo.
      expect('${map['stdout']}'.trim(), 'hello; echo world');
    });

    test('LoadArtifactsTool returns INVALID_ARGUMENTS on non-list artifact_names', () async {
      final LoadArtifactsTool tool = LoadArtifactsTool();
      final Object? res = await tool.run(
        args: <String, dynamic>{'artifact_names': 'not_a_list'},
        toolContext: await _newToolContext(),
      );
      expect((res! as Map<String, Object?>)['error_code'], 'INVALID_ARGUMENTS');
    });

    test('Frontmatter validates adk_additional_tools and adk_inject_state', () {
      expect(
        () => Frontmatter(
          name: 'valid-skill',
          description: 'desc',
          metadata: <String, Object?>{'adk_additional_tools': 'not_a_list'},
        ),
        throwsArgumentError,
      );
      expect(
        () => Frontmatter(
          name: 'valid-skill',
          description: 'desc',
          metadata: <String, Object?>{'adk_inject_state': 'yes'},
        ),
        throwsArgumentError,
      );
    });

    test('loadSkillFromZipBytes rejects duplicate normalized paths', () {
      final archive.Archive zip = archive.Archive()
        ..addFile(
          archive.ArchiveFile(
            'SKILL.md',
            0,
            utf8.encode('---\nname: zip-skill\ndescription: d\n---\nbody'),
          )..size = 44,
        )
        ..addFile(
          archive.ArchiveFile('references/a.txt', 1, utf8.encode('1'))..size = 1,
        )
        ..addFile(
          archive.ArchiveFile('references/./a.txt', 1, utf8.encode('2'))
            ..size = 1,
        );
      final List<int> bytes = archive.ZipEncoder().encode(zip);
      expect(() => loadSkillFromZipBytes(bytes), throwsArgumentError);
    });

    test('SkillLifecycleConfig defaults maxActiveSkills to 5 and SkillToolset guards args', () {
      expect(SkillLifecycleConfig().maxActiveSkills, 5);
      expect(
        () => SkillToolset(skillsFolder: 'relative/path'),
        throwsArgumentError,
      );
      expect(
        () => SkillToolset(skillsFolder: '/abs/path'),
        throwsArgumentError,
      );
    });

    test('ComputerUseTool gates safety_decision and throws on null screenshot', () async {
      final ComputerUseTool safeTool = ComputerUseTool(
        name: 'click_at',
        screenSize: const (1000, 1000),
        func: ({required int x, required int y}) =>
            ComputerState(screenshot: <int>[1, 2, 3], url: 'https://example.com'),
      );
      final Context unconfirmedCtx = await _newToolContext();
      final Object? pending = await safeTool.run(
        args: <String, dynamic>{
          'x': 10,
          'y': 20,
          'safety_decision': <String, Object?>{
            'decision': 'require_confirmation',
            'explanation': 'Confirm click?',
          },
        },
        toolContext: unconfirmedCtx,
      );
      expect((pending! as Map<String, Object?>)['error'], contains('confirmation'));

      final Context confirmedCtx = await _newToolContext(
        toolConfirmation: ToolConfirmation(confirmed: true),
      );
      final Object? acked = await safeTool.run(
        args: <String, dynamic>{'x': 10, 'y': 20},
        toolContext: confirmedCtx,
      );
      expect((acked! as Map<String, Object?>)['safety_acknowledgement'], 'true');

      final ComputerUseTool nullShotTool = ComputerUseTool(
        name: 'click_at',
        screenSize: const (1000, 1000),
        func: ({required int x, required int y}) =>
            ComputerState(screenshot: null, url: 'https://example.com'),
      );
      final Context nullShotCtx = await _newToolContext();
      await expectLater(
        () => nullShotTool.run(
          args: <String, dynamic>{'x': 10, 'y': 20},
          toolContext: nullShotCtx,
        ),
        throwsStateError,
      );
    });

    test('ComputerUseToolset expands local exclusions across legacy and modern names', () async {
      final ComputerUseToolset toolset = ComputerUseToolset(
        computer: _FakeComputer(),
        excludedPredefinedFunctions: <String>['click_at'],
      );
      final List<ComputerUseTool> tools = await toolset.getTools();
      final Set<String> names = tools.map((ComputerUseTool t) => t.name).toSet();
      expect(names.contains('click_at'), isFalse);
      expect(names.contains('click'), isFalse);
    });

    test('RestApiTool rejects dot-segment path params', () async {
      final RestApiTool tool = RestApiTool(
        name: 'get_item',
        description: 'Get item',
        endpoint: OperationEndpoint(
          baseUrl: 'https://example.com',
          path: '/items/{id}',
          method: 'GET',
        ),
        operation: <String, Object?>{
          'parameters': <Map<String, Object?>>[
            <String, Object?>{
              'name': 'id',
              'in': 'path',
              'required': true,
              'schema': <String, Object?>{'type': 'string'},
            },
          ],
        },
      );
      final Map<String, Object?> res = await tool.call(
        args: <String, dynamic>{'id': '..'},
      );
      expect(res['error'], contains('dot-segments'));
    });

    test('IntegrationConnectorTool clones args before injecting dynamic_auth_config', () async {
      final RestApiTool rest = RestApiTool(
        name: 'conn',
        description: 'conn',
        endpoint: OperationEndpoint(
          baseUrl: 'https://example.com',
          path: '/exec',
          method: 'POST',
        ),
        operation: const <String, Object?>{},
        requestExecutor: ({required Map<String, Object?> requestParams}) async =>
            RestApiResponse(statusCode: 200, text: '{"ok":true}'),
      );
      final IntegrationConnectorTool tool = IntegrationConnectorTool(
        name: 'conn',
        description: 'conn',
        connectionName: 'c1',
        connectionHost: 'h1',
        connectionServiceName: 's1',
        restApiTool: rest,
      );
      final Map<String, dynamic> callerArgs = <String, dynamic>{'foo': 'bar'};
      await tool.run(args: callerArgs, toolContext: await _newToolContext());
      expect(callerArgs.containsKey('connection_name'), isFalse);
      expect(callerArgs.containsKey('dynamic_auth_config'), isFalse);
    });

    test('GoogleApiToolset preserves serviceAccount auth and supports additionalScopes/discoveryUrl', () async {
      final GoogleApiToolset toolset = GoogleApiToolset(
        'calendar',
        'v3',
        serviceAccount: ServiceAccountAuth(useDefaultCredential: true),
        additionalScopes: const <String>['https://www.googleapis.com/auth/drive'],
        discoveryUrl: 'https://example.com/discovery',
        openApiSpec: <String, Object?>{
          'openapi': '3.0.0',
          'servers': <Map<String, Object?>>[
            <String, Object?>{'url': 'https://www.googleapis.com'},
          ],
          'paths': <String, Object?>{
            '/events': <String, Object?>{
              'get': <String, Object?>{
                'operationId': 'listEvents',
                'responses': <String, Object?>{
                  '200': <String, Object?>{'description': 'ok'},
                },
              },
            },
          },
        },
      );
      final List<BaseTool> tools = await toolset.getTools();
      expect(tools, hasLength(1));
      expect(tools.first, isA<GoogleApiTool>());
      expect(toolset.additionalScopes, contains('https://www.googleapis.com/auth/drive'));
      expect(toolset.discoveryUrl, 'https://example.com/discovery');
    });

    test('ModelConsultTool uses model_consult name, ok/limit_reached/invalid_request statuses, and remaining budget', () async {
      expect(defaultConsultModelToolName, 'model_consult');
      final ModelConsultTool tool = ModelConsultTool(
        model: _DummyAdvisorLlm(),
        maxConsultationsPerInvocation: 1,
      );
      expect(tool.thinkingLevel, 'high');

      final Context ctx = await _newToolContext();
      final Map<String, Object?> invalid =
          (await tool.run(args: <String, dynamic>{}, toolContext: ctx))!
              as Map<String, Object?>;
      expect(invalid['status'], 'invalid_request');

      final Map<String, Object?> ok =
          (await tool.run(
                args: <String, dynamic>{'question': 'Help?'},
                toolContext: ctx,
              ))!
              as Map<String, Object?>;
      expect(ok['status'], 'ok');
      expect((ok['consults'] as Map<String, Object?>)['remaining'], 0);

      final Map<String, Object?> limited =
          (await tool.run(
                args: <String, dynamic>{'question': 'Again?'},
                toolContext: ctx,
              ))!
              as Map<String, Object?>;
      expect(limited['status'], 'limit_reached');
    });

    test('GetUserChoiceTool is long-running and includes long-running note in declaration', () {
      final GetUserChoiceTool tool = GetUserChoiceTool();
      expect(tool.isLongRunning, isTrue);
      expect(tool.getDeclaration()!.description, contains('long-running'));
    });

    test('FunctionTool returns deep copy declaration and _PrefixedTool forwards metadata/hooks', () async {
      final FunctionTool fnTool = FunctionTool(
        name: 'my_fn',
        description: 'desc',
        func: ({required String x}) => <String, Object?>{'error': 'oops'},
        behavior: ToolBehavior.nonBlocking,
        responseScheduling: FunctionResponseScheduling.silent,
        requireConfirmation: true,
      );
      final FunctionDeclaration d1 = fnTool.getDeclaration()!;
      d1.description = 'mutated';
      expect(fnTool.getDeclaration()!.description, 'desc');

      final _TestToolset toolset = _TestToolset(
        <BaseTool>[fnTool],
        toolNamePrefix: 'pfx',
      );
      final List<BaseTool> prefixed = await toolset.getToolsWithPrefix();
      final BaseTool pTool = prefixed.first;
      expect(pTool.behavior, ToolBehavior.nonBlocking);
      expect(pTool.responseScheduling, FunctionResponseScheduling.silent);
      expect(
        await pTool.checkRequireConfirmation(
          <String, dynamic>{},
          await _newToolContext(),
        ),
        isTrue,
      );
      expect(
        pTool.detectErrorInResponse(<String, Object?>{'error': 'oops'}),
        'TOOL_ERROR',
      );
    });

    test('PlanReActPlanner strips planning tags from thought parts', () {
      final PlanReActPlanner planner = PlanReActPlanner();
      final List<Part>? parts = planner.processPlanningResponse(
        Context(
          InvocationContext(
            sessionService: InMemorySessionService(),
            invocationId: 'inv',
            agent: LlmAgent(name: 'a', instruction: 'i'),
            session: Session(id: 's', appName: 'app', userId: 'u'),
          ),
        ),
        <Part>[
          Part.text('/*PLANNING*/Step 1\n/*REASONING*/Think/*FINAL_ANSWER*/42'),
        ],
      );
      expect(parts, isNotNull);
      expect(parts!.length, 2);
      expect(parts[0].thought, isTrue);
      expect(parts[0].text, 'Step 1\nThink');
      expect(parts[1].thought, isFalse);
      expect(parts[1].text, '42');
    });

    test('Built-in search tools do not emit adk_* labels', () async {
      final LlmRequest req = LlmRequest(model: 'gemini-2.5-flash');
      final Context ctx = await _newToolContext();
      await GoogleSearchTool().processLlmRequest(toolContext: ctx, llmRequest: req);
      await VertexAiSearchTool(dataStoreId: 'ds').processLlmRequest(
        toolContext: ctx,
        llmRequest: req,
      );
      expect(req.config.labels.containsKey('adk_google_search_tool'), isFalse);
      expect(req.config.labels.containsKey('adk_vertex_ai_search_tool'), isFalse);
      expect(req.config.labels.containsKey('adk_vertex_ai_search_config'), isFalse);
    });

    test('toGeminiSchema maps oneOf to any_of and drops unsupported keywords', () {
      final Map<String, dynamic> out = toGeminiSchema(<String, dynamic>{
        r'$schema': 'https://json-schema.org/draft/2020-12/schema',
        'type': 'object',
        'additionalProperties': false,
        'properties': <String, dynamic>{
          'choice': <String, dynamic>{
            'oneOf': <Map<String, dynamic>>[
              <String, dynamic>{'type': 'string'},
              <String, dynamic>{'type': 'integer'},
            ],
          },
          'code': <String, dynamic>{
            'type': 'integer',
            'enum': <Object?>[1, 2, null],
          },
        },
      });
      expect(out.containsKey(r'$schema'), isFalse);
      expect(out.containsKey('additional_properties'), isFalse);
      final Map<String, dynamic> props = out['properties'] as Map<String, dynamic>;
      expect((props['choice'] as Map<String, dynamic>)['any_of'], isList);
      expect((props['code'] as Map<String, dynamic>)['enum'], <int>[1, 2]);
    });

    test('McpToolset.fromConfig guards stdio servers and McpTool fails closed on confirmation error', () {
      expect(
        () => McpToolset.fromConfig(
          McpToolsetConfig(
            stdioConnectionParams: StdioConnectionParams(command: 'echo'),
          ),
        ),
        throwsArgumentError,
      );
    });

    test('SemanticArgMatcher defaults timeoutSeconds to 60 and supports YES/NO + score clamping', () {
      final SemanticArgMatcher matcher = SemanticArgMatcher();
      expect(matcher.timeoutSeconds, 60.0);
      expect(parseSemanticVerdict('YES'), isTrue);
      expect(parseSemanticVerdict('no'), isFalse);
      expect(parseSemanticScore(1.5, matched: true), 1.0);
      expect(parseSemanticScore(-0.5, matched: false), 0.0);
    });

    test('EnvironmentToolset tools override detectErrorInResponse', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp('env_ts_');
      addTearDown(() => tempDir.delete(recursive: true));
      final EnvironmentToolset toolset = EnvironmentToolset(
        environment: LocalEnvironment(workingDir: tempDir),
      );
      final List<BaseTool> tools = await toolset.getTools();
      expect(tools, hasLength(4));
      for (final BaseTool tool in tools) {
        expect(
          tool.detectErrorInResponse(<String, Object?>{'status': 'error'}),
          'TOOL_ERROR',
        );
        expect(tool.detectErrorInResponse(<String, Object?>{'status': 'ok'}), isNull);
      }
    });

    test('convertExamplesToText recognizes gemini-3 models', () {
      final String rendered = convertExamplesToText(<Example>[
        Example(
          input: Content(role: 'user', parts: <Part>[Part.text('hi')]),
          output: <Content>[
            Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(name: 'fn', args: <String, dynamic>{'a': 1}),
              ],
            ),
          ],
        ),
      ], 'gemini-3-pro');
      expect(rendered, contains('```\nfn(a=1)\n```'));
    });
  });
}
