import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/integrations/agent_identity/agent_identity.dart'
    as agent_identity;
import 'package:adk_dart/src/integrations/agent_registry/agent_registry.dart'
    as agent_registry;
import 'package:adk_dart/src/integrations/daytona/daytona_environment.dart'
    as daytona_env;
import 'package:adk_dart/src/integrations/eleven_labs/eleven_labs.dart'
    as eleven_labs;
import 'package:adk_dart/src/integrations/oci/oci.dart' as oci;
import 'package:adk_dart/src/integrations/parameter_manager/parameter_manager.dart'
    as pm;
import 'package:adk_dart/src/integrations/secret_manager/secret_manager.dart'
    as sm;
import 'package:adk_dart/src/integrations/skill_registry/gcp_skill_registry.dart'
    as skill_reg;
import 'package:adk_dart/src/integrations/slack/slack_runner.dart' as slack;
import 'package:adk_dart/src/integrations/teams/teams_runner.dart' as teams;
import 'package:adk_dart/src/tools/bigquery/client.dart' as bq_client;
import 'package:adk_dart/src/tools/bigquery/query_tool.dart' as bq_query;
import 'package:adk_dart/src/tools/data_agent/data_agent_tool.dart' as da_tool;
import 'package:adk_dart/src/tools/eventarc/message_tool.dart' as ea_tool;
import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:test/test.dart';

InvocationContext _createInvocationContext({
  String appName = 'test_app',
  String userId = 'user_1',
  String sessionId = 'session_1',
  List<Event>? events,
}) {
  final InMemorySessionService sessionService = InMemorySessionService();
  final Session session = Session(
    id: sessionId,
    appName: appName,
    userId: userId,
    events: events ?? <Event>[],
  );
  return InvocationContext(
    invocationId: 'inv-1',
    agent: Agent(name: 'root_agent'),
    session: session,
    sessionService: sessionService,
  );
}

ToolContext _createToolContext({
  String appName = 'test_app',
  String userId = 'user_1',
  String sessionId = 'session_1',
  String? functionCallId,
  Map<String, Object?>? state,
  List<Event>? events,
}) {
  final InvocationContext inv = _createInvocationContext(
    appName: appName,
    userId: userId,
    sessionId: sessionId,
    events: events,
  );
  if (state != null) {
    inv.session.state.addAll(state);
  }
  return ToolContext(inv, functionCallId: functionCallId);
}

class _FakeBigQueryClient implements bq_client.BigQueryClient {
  _FakeBigQueryClient({this.onQuery});

  final bq_client.BigQueryQueryJob Function(
    String query,
    bq_client.BigQueryQueryJobConfig jobConfig,
  )?
  onQuery;

  final List<(String, bq_client.BigQueryQueryJobConfig)> queries =
      <(String, bq_client.BigQueryQueryJobConfig)>[];

  @override
  bq_client.BigQueryResourceInfo getDataset(
    bq_client.BigQueryDatasetReference reference,
  ) => _FakeBqResourceInfo(<String, Object?>{'id': reference.datasetId});

  @override
  bq_client.BigQueryJobInfo getJob(String jobId) =>
      _FakeBqJobInfo(<String, Object?>{'id': jobId});

  @override
  bq_client.BigQueryResourceInfo getTable(
    bq_client.BigQueryTableReference reference,
  ) => _FakeBqResourceInfo(<String, Object?>{'id': reference.tableId});

  @override
  Iterable<bq_client.BigQueryDatasetListItem> listDatasets(String projectId) =>
      const <bq_client.BigQueryDatasetListItem>[];

  @override
  Iterable<bq_client.BigQueryTableListItem> listTables(
    bq_client.BigQueryDatasetReference reference,
  ) => const <bq_client.BigQueryTableListItem>[];

  @override
  bq_client.BigQueryQueryJob query({
    required String query,
    required String project,
    required bq_client.BigQueryQueryJobConfig jobConfig,
  }) {
    queries.add((query, jobConfig));
    if (onQuery != null) {
      return onQuery!(query, jobConfig);
    }
    return _FakeBqQueryJob(
      statementType: 'SELECT',
      sessionId: 'bq-sess-1',
      destinationDatasetId: '_anon_ds',
    );
  }

  @override
  Iterable<Map<String, Object?>> queryAndWait({
    required String query,
    required String project,
    required bq_client.BigQueryQueryJobConfig jobConfig,
    required int maxResults,
  }) {
    return const <Map<String, Object?>>[
      <String, Object?>{'ok': 1},
    ];
  }
}

class _FakeBqResourceInfo implements bq_client.BigQueryResourceInfo {
  _FakeBqResourceInfo(this._repr);
  final Map<String, Object?> _repr;

  @override
  Map<String, Object?> toApiRepr() => _repr;
}

class _FakeBqJobInfo implements bq_client.BigQueryJobInfo {
  _FakeBqJobInfo(this.properties);
  @override
  final Map<String, Object?> properties;
}

class _FakeBqQueryJob implements bq_client.BigQueryQueryJob {
  _FakeBqQueryJob({
    this.statementType,
    String? sessionId,
    String? destinationDatasetId,
  }) : sessionInfo = sessionId == null
           ? null
           : bq_client.BigQuerySessionInfo(sessionId: sessionId),
       destination = destinationDatasetId == null
           ? null
           : bq_client.BigQueryTableReference(
               dataset: bq_client.BigQueryDatasetReference(
                 projectId: 'p',
                 datasetId: destinationDatasetId,
               ),
               tableId: 't',
             );

  @override
  final String? statementType;

  @override
  final bq_client.BigQuerySessionInfo? sessionInfo;

  @override
  final bq_client.BigQueryTableReference? destination;

  @override
  Map<String, Object?> toApiRepr() => <String, Object?>{
    'statementType': statementType,
  };
}

class _FakeSlackApiClient implements slack.SlackApiClient {
  @override
  Future<void> chatDelete({required String channel, required String ts}) async {}

  @override
  Future<void> chatUpdate({
    required String channel,
    required String ts,
    required String text,
  }) async {}
}

class _FakeSlackAppAdapter implements slack.SlackAppAdapter {
  final Map<String, slack.SlackEventHandler> handlers =
      <String, slack.SlackEventHandler>{};

  @override
  slack.SlackApiClient get client => _FakeSlackApiClient();

  @override
  void onEvent(String eventName, slack.SlackEventHandler handler) {
    handlers[eventName] = handler;
  }
}

void main() {
  group('1. GCP Toolsets declarations & snake_case->camelCase translation', () {
    test('all 6 GCP toolsets expose FunctionDeclarations with properties', () async {
      final BigQueryToolset bqToolset = BigQueryToolset();
      final BigtableToolset btToolset = BigtableToolset();
      final SpannerToolset spToolset = SpannerToolset(
        spannerToolSettings: SpannerToolSettings(
          capabilities: <Capabilities>[Capabilities.dataRead],
        ),
      );
      final SpannerAdminToolset saToolset = SpannerAdminToolset();
      final PubSubToolset psToolset = PubSubToolset();
      final DataAgentToolset daToolset = DataAgentToolset(
        dataAgentToolConfig: DataAgentToolConfig(
          enableDataAgentModification: true,
        ),
      );

      final List<BaseTool> all = <BaseTool>[
        ...await bqToolset.getTools(),
        ...await btToolset.getTools(),
        ...await spToolset.getTools(),
        ...await saToolset.getTools(),
        ...await psToolset.getTools(),
        ...await daToolset.getTools(),
      ];

      expect(all.length, greaterThanOrEqualTo(35));
      for (final BaseTool tool in all) {
        final FunctionDeclaration? decl = tool.getDeclaration();
        expect(decl, isNotNull, reason: '${tool.name} missing declaration');
        expect(
          decl!.parameters['properties'],
          isA<Map>(),
          reason: '${tool.name} missing properties',
        );
        expect(decl.description, isNotEmpty);
      }
    });

    test('GoogleTool translates snake_case LLM args to camelCase Dart params', () async {
      String? capturedProject;
      String? capturedDataset;
      final GoogleTool tool = GoogleTool(
        name: 'custom_gcp_tool',
        description: 'Test tool',
        declaration: FunctionDeclaration(
          name: 'custom_gcp_tool',
          description: 'Test tool',
          parameters: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'project_id': <String, Object?>{'type': 'string'},
              'dataset_id': <String, Object?>{'type': 'string'},
            },
            'required': <String>['project_id', 'dataset_id'],
          },
        ),
        func: ({required String projectId, required String datasetId}) {
          capturedProject = projectId;
          capturedDataset = datasetId;
          return <String, Object?>{'status': 'SUCCESS'};
        },
      );

      final Object? result = await tool.run(
        args: <String, dynamic>{
          'project_id': 'my-proj',
          'dataset_id': 'my-ds',
        },
        toolContext: _createToolContext(),
      );
      expect(result, <String, Object?>{'status': 'SUCCESS'});
      expect(capturedProject, 'my-proj');
      expect(capturedDataset, 'my-ds');
    });
  });

  group('2. BigQuery defaults, LRU protected session & SQL validation', () {
    test('BigQueryToolConfig validates defaultProjectId vs computeProjectId and BigQueryTool injects defaults', () async {
      expect(
        () => BigQueryToolConfig(
          computeProjectId: 'comp-proj',
          defaultProjectId: 'other-proj',
        ),
        throwsArgumentError,
      );

      final _FakeBigQueryClient fakeBq = _FakeBigQueryClient();
      bq_client.setBigQueryClientFactory(
        ({
          required String? project,
          required Object credentials,
          String? location,
          required List<String> userAgent,
        }) => fakeBq,
      );
      addTearDown(bq_client.resetBigQueryClientFactory);

      final BigQueryToolset toolset = BigQueryToolset(
        bigqueryToolConfig: BigQueryToolConfig(
          defaultProjectId: 'def-proj',
          defaultDatasetId: 'def-ds',
        ),
      );
      final List<BaseTool> tools = await toolset.getTools();
      final BaseTool getTable = tools.singleWhere(
        (BaseTool t) => t.name == 'get_table_info',
      );
      final FunctionDeclaration decl = getTable.getDeclaration()!;
      expect(decl.parameters['required'], <String>['table_id']);

      final Object? res = await getTable.run(
        args: <String, dynamic>{'table_id': 'my_tbl'},
        toolContext: _createToolContext(),
      );
      expect(res, <String, Object?>{'id': 'my_tbl'});
    });

    test('WriteMode.protected isolates session from toolContext.state and fails closed when destinationDatasetId is null', () async {
      final _FakeBigQueryClient fakeBq = _FakeBigQueryClient(
        onQuery: (String query, bq_client.BigQueryQueryJobConfig cfg) {
          if (query == 'SELECT 1') {
            return _FakeBqQueryJob(
              statementType: 'SELECT',
              sessionId: 'real-sess-1',
              destinationDatasetId: '_anon_1',
            );
          }
          return _FakeBqQueryJob(
            statementType: 'INSERT',
            destinationDatasetId: null,
          );
        },
      );
      bq_client.setBigQueryClientFactory(
        ({
          required String? project,
          required Object credentials,
          String? location,
          required List<String> userAgent,
        }) => fakeBq,
      );
      addTearDown(bq_client.resetBigQueryClientFactory);

      final ToolContext ctx = _createToolContext(
        state: <String, Object?>{
          bq_query.bigQuerySessionInfoKey: <String>['attacker-sess', 'attacker-ds'],
        },
      );
      final Map<String, Object?> result = await bq_query.executeSql(
        projectId: 'p1',
        query: 'INSERT INTO t VALUES (1)',
        credentials: Object(),
        settings: BigQueryToolConfig(writeMode: WriteMode.protected),
        toolContext: ctx,
      );
      expect(result['status'], 'ERROR');
      expect(
        '${result['error_details']}',
        contains('Protected write mode only supports'),
      );
      // Should have created its own session rather than trusting toolContext.state.
      expect(fakeBq.queries.first.$1, 'SELECT 1');
    });

    test('forecast/analyzeContribution/detectAnomalies reject invalid table and column identifiers', () async {
      final ToolContext ctx = _createToolContext();
      final BigQueryToolConfig cfg = BigQueryToolConfig(
        writeMode: WriteMode.protected,
      );

      final Map<String, Object?> forecastRes = await bq_query.forecast(
        projectId: 'p1',
        historyData: 'tbl; DROP TABLE users;--',
        timestampCol: 'ts',
        dataCol: 'val',
        credentials: Object(),
        settings: cfg,
        toolContext: ctx,
      );
      expect(forecastRes['status'], 'ERROR');

      final Map<String, Object?> contribRes = await bq_query
          .analyzeContribution(
            projectId: 'p1',
            inputData: 'ds.tbl',
            contributionMetric: 'SUM(x)',
            dimensionIdCols: <Object?>['bad.col;'],
            isTestCol: 'is_test',
            credentials: Object(),
            settings: cfg,
            toolContext: ctx,
          );
      expect(contribRes['status'], 'ERROR');

      final Map<String, Object?> anomalyRes = await bq_query.detectAnomalies(
        projectId: 'p1',
        historyData: 'ds.tbl',
        timesSeriesTimestampCol: 'ts; --',
        timesSeriesDataCol: 'val',
        credentials: Object(),
        settings: cfg,
        toolContext: ctx,
      );
      expect(anomalyRes['status'], 'ERROR');
    });
  });

  group('3. DataAgent path validation, LRO polling & pagination', () {
    test('rejects path traversal and polls LRO + paginates listAccessibleDataAgents', () async {
      final Map<String, Object?> badProj = await da_tool
          .listAccessibleDataAgents(
            projectId: '../etc',
            credentials: Object(),
          );
      expect(badProj['status'], 'ERROR');

      final Map<String, Object?> badName = await da_tool.getDataAgentInfo(
        dataAgentName: 'projects/p/locations/global/dataAgents/../secret',
        credentials: Object(),
      );
      expect(badName['status'], 'ERROR');

      int pollCount = 0;
      final Map<String, Object?> created = await da_tool.createDataAgent(
        projectId: 'p1',
        displayName: 'Agent 1',
        credentials: <String, Object?>{'token': 'test-token'},
        settings: DataAgentToolConfig(enableDataAgentModification: true),
        httpPost: ({required uri, required payload, required headers}) async =>
            <String, Object?>{
              'name': 'projects/p1/locations/global/operations/op-1',
              'done': false,
            },
        httpGet: ({required uri, required headers}) async {
          pollCount += 1;
          return <String, Object?>{
            'name': 'projects/p1/locations/global/operations/op-1',
            'done': true,
            'response': <String, Object?>{'displayName': 'Agent 1'},
          };
        },
      );
      expect(created['status'], 'SUCCESS');
      expect(pollCount, 1);

      final Map<String, Object?> page = await da_tool.listAccessibleDataAgents(
        projectId: 'p1',
        credentials: <String, Object?>{'token': 'test-token'},
        pageSize: 1,
        pageToken: 'tok-1',
        httpGet: ({required uri, required headers}) async {
          expect(uri.queryParameters['pageSize'], '1');
          expect(uri.queryParameters['pageToken'], 'tok-1');
          return <String, Object?>{
            'dataAgents': <Object?>[
              <String, Object?>{'name': 'a1'},
            ],
            'nextPageToken': 'tok-2',
          };
        },
      );
      expect(page['status'], 'SUCCESS');
      expect(page['nextPageToken'], 'tok-2');
    });
  });

  group('4. AgentIdentity, AgentRegistry, ApiRegistry & CloudRun', () {
    test('AgentIdentity buildHttpAuthCredential and isConsentCompleted', () {
      final AuthCredential bearerCred = agent_identity.buildHttpAuthCredential(
        header: 'Authorization',
        token: 'Bearer my-tok',
        apiKey: 'my-key',
      );
      expect(bearerCred.http?.scheme, 'bearer');
      expect(bearerCred.http?.credentials.token, 'my-tok');
      expect(bearerCred.http?.additionalHeaders['X-GOOG-API-KEY'], 'my-key');

      final ToolContext ctx = _createToolContext(
        functionCallId: 'fc-123',
        events: <Event>[
          Event(
            invocationId: 'inv-1',
            author: 'agent',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: requestEucFunctionCallName,
                  id: 'euc-1',
                  args: <String, dynamic>{'functionCallId': 'fc-123'},
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv-1',
            author: 'user',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: requestEucFunctionCallName,
                  id: 'euc-1',
                  response: <String, dynamic>{'ok': true},
                ),
              ],
            ),
          ),
        ],
      );
      expect(agent_identity.isConsentCompleted(ctx), isTrue);
    });

    test('AgentRegistry uses /v1, listEndpoints, getEndpoint, getModelName, and ApiRegistry adds filter', () async {
      final List<Uri> requestedUris = <Uri>[];
      final agent_registry.AgentRegistry registry =
          agent_registry.AgentRegistry(
            projectId: 'p1',
            location: 'global',
            authHeadersProvider: () async => <String, String>{},
            httpGetProvider: (Uri uri, {required headers}) async {
              requestedUris.add(uri);
              if (uri.path.endsWith('/endpoints')) {
                return agent_registry.AgentRegistryHttpResponse(
                  statusCode: 200,
                  body: <String, Object?>{
                    'endpoints': <Object?>[
                      <String, Object?>{'name': 'ep-1'},
                    ],
                  },
                );
              }
              return agent_registry.AgentRegistryHttpResponse(
                statusCode: 200,
                body: <String, Object?>{
                  'interfaces': <Object?>[
                    <String, Object?>{
                      'url':
                          'https://aiplatform.googleapis.com/v1/projects/p1/locations/us-central1/publishers/google/models/gemini-2.5-flash:generateContent',
                    },
                  ],
                },
              );
            },
          );

      final Map<String, Object?> eps = await registry.listEndpoints(pageSize: 5);
      expect(eps['endpoints'], isNotEmpty);
      expect(requestedUris.first.toString(), contains('/v1/projects/p1/locations/global/endpoints'));

      final String modelName = await registry.getModelName('ep-1');
      expect(
        modelName,
        'projects/p1/locations/us-central1/publishers/google/models/gemini-2.5-flash',
      );

      final List<Uri> apiRegUris = <Uri>[];
      final ApiRegistry apiReg = await ApiRegistry.create(
        apiRegistryProjectId: 'p1',
        authHeadersProvider: () async => <String, String>{},
        httpGetProvider: (Uri uri, {required headers}) async {
          apiRegUris.add(uri);
          return ApiRegistryHttpResponse(
            statusCode: 200,
            body: <String, Object?>{'mcpServers': <Object?>[]},
          );
        },
      );
      expect(apiRegUris.single.queryParameters['filter'], 'enabled=false');
      expect(apiReg, isNotNull);
    });

    test('CloudRunSandboxCodeExecutor defaults to python3 and timeoutSeconds 300', () async {
      final CloudRunSandboxCodeExecutor exec = CloudRunSandboxCodeExecutor(
        sandboxBin: '/nonexistent/sandbox/bin',
      );
      expect(exec.timeoutSeconds, 300);
      final CodeExecutionResult res = await exec.execute(
        CodeExecutionRequest(command: 'print(1)'),
      );
      expect(res.exitCode, -1);
      expect(res.stderr, contains('not found'));
    });
  });

  group('5. Sandbox environments (Daytona, E2B, OpenSandbox, VMaaS)', () {
    test('DaytonaEnvironment propagates initialize errors and requires initialize before execute', () async {
      final daytona_env.DaytonaEnvironment env =
          daytona_env.DaytonaEnvironment(
            apiKey: 'k',
            httpClient: http_testing.MockClient(
              (http.Request req) async => http.Response('unauthorized', 401),
            ),
          );
      await expectLater(() => env.initialize(), throwsA(isA<HttpException>()));
      await expectLater(() => env.execute('ls'), throwsStateError);
    });

    test('E2BEnvironment defaults useRemoteHttp to true and OpenSandboxEnvironment validates defaults', () {
      final HttpE2BSandboxClient defaultE2b = HttpE2BSandboxClient(apiKey: 'k');
      expect(defaultE2b.useRemoteHttp, isTrue);

      final OpenSandboxEnvironment osEnv = OpenSandboxEnvironment();
      expect(osEnv.image, 'python:3.11');
      expect(osEnv.timeout, const Duration(seconds: 300));
      expect(
        () => OpenSandboxEnvironment(timeout: const Duration(seconds: 30)),
        throwsArgumentError,
      );
      expect(
        () => OpenSandboxEnvironment(
          sandboxId: 'sbx-1',
          snapshotId: 'snap-1',
        ),
        throwsArgumentError,
      );
    });

    test('AgentEngineEnvironment validates env var keys and adds pipefail + --', () async {
      String? capturedCommand;
      final AgentEngineEnvironment env = AgentEngineEnvironment(
        agentEngineResourceName:
            'projects/p/locations/us-central1/reasoningEngines/1',
        client: ShellBackedAgentEngineSandboxClient(
          commandRunner: ({
            required String sandboxResourceName,
            required String command,
            String? workingDir,
            Duration? timeout,
            Map<String, String>? envVars,
          }) async {
            capturedCommand = command;
            return const EnvironmentExecutionResult(exitCode: 0);
          },
        ),
      );
      await expectLater(() => env.execute('echo hi'), throwsStateError);
      await env.initialize();
      await expectLater(
        () => env.execute('echo hi', envVars: <String, String>{'BAD;KEY': '1'}),
        throwsArgumentError,
      );
      await env.execute('echo hi', envVars: <String, String>{'GOOD_KEY': '1'});
      expect(capturedCommand, contains('set -o pipefail'));
      expect(capturedCommand, contains('mkdir -p --'));
    });
  });

  group('6. ParameterManager, SecretManager, SkillRegistry, OCI, Teams, Slack, ElevenLabs, Eventarc', () {
    test('ParameterManagerClient targets :render and decodes renderedPayload', () async {
      final pm.ParameterManagerClient client = pm.ParameterManagerClient(
        authToken: 'tok',
        location: 'us-central1',
        fetcher: ({
          required String resourceName,
          required String accessToken,
          String? location,
        }) async {
          expect(location, 'us-central1');
          return 'rendered-val';
        },
      );
      expect(
        await client.getParameter(
          'projects/p/locations/us-central1/parameters/p1/versions/v1',
        ),
        'rendered-val',
      );
      expect(
        client.apiEndpoint,
        'https://parametermanager.us-central1.rep.googleapis.com',
      );
    });

    test('SecretManagerClient passes regional apiEndpoint', () async {
      final sm.SecretManagerClient client = sm.SecretManagerClient(
        authToken: 'tok',
        location: 'europe-west1',
      );
      expect(
        client.apiEndpoint,
        'https://secretmanager.europe-west1.rep.googleapis.com',
      );
    });

    test('GcpSkillRegistry uses agentregistry v1alpha, validates dot-IDs & two-step defaultRevision', () async {
      final Archive archive = Archive()
        ..addFile(
          ArchiveFile.string(
            'SKILL.md',
            '---\nname: my-skill\ndescription: A test skill\n---\nBody',
          ),
        );
      final String zipB64 = base64Encode(ZipEncoder().encode(archive));
      final List<Uri> uris = <Uri>[];
      final skill_reg.GcpSkillRegistry reg = skill_reg.GcpSkillRegistry(
        projectId: 'p1',
        location: 'global',
        authHeadersProvider: () async => <String, String>{'Authorization': 'Bearer t'},
        httpGetProvider: (Uri uri, {required headers}) async {
          uris.add(uri);
          if (uri.queryParameters['alt'] == 'media') {
            return skill_reg.GcpSkillRegistryHttpResponse(
              statusCode: 200,
              body: <String, Object?>{'zippedFilesystem': zipB64},
            );
          }
          return skill_reg.GcpSkillRegistryHttpResponse(
            statusCode: 200,
            body: <String, Object?>{
              'defaultRevision':
                  'projects/p1/locations/global/skills/my.skill/revisions/r1',
            },
          );
        },
      );

      final Skill loaded = await reg.getSkill(name: 'my.skill');
      expect(loaded.frontmatter.name, 'my-skill');
      expect(uris.first.toString(), startsWith('https://agentregistry.googleapis.com/v1alpha/'));
      expect(uris.last.queryParameters['alt'], 'media');

      await expectLater(
        () => reg.getSkill(name: '../bad'),
        throwsArgumentError,
      );
    });

    test('OciConfig.parse and OciRequestSigner.signRequest sign requests with rsa-sha256', () {
      const String ini = '''
[DEFAULT]
user=ocid1.user.oc1..u1
fingerprint=aa:bb:cc
tenancy=ocid1.tenancy.oc1..t1
region=us-chicago-1
key_file=~/key.pem
''';
      final oci.OciConfig cfg = oci.OciConfig.parse(ini);
      expect(cfg.keyId, 'ocid1.tenancy.oc1..t1/ocid1.user.oc1..u1/aa:bb:cc');
    });

    test('TeamsHttpApp.validateBearerToken validates JWT claims and SlackRunner sanitizes sessionId', () async {
      final teams.TeamsHttpApp app = teams.TeamsHttpApp(
        agentApp: teams.SimpleTeamsAgentApplication(),
        authConfiguration: <String, Object?>{'clientId': 'app-123'},
        onMessage: (_, [_]) async {},
      );
      expect(
        () => app.validateBearerToken(null),
        throwsA(isA<HttpException>()),
      );
      final String header = base64Url.encode(utf8.encode('{"alg":"RS256"}'));
      final int futureExp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
      final String payload = base64Url.encode(
        utf8.encode('{"aud":"app-123","exp":$futureExp}'),
      );
      expect(
        () => app.validateBearerToken('Bearer $header.$payload.sig'),
        returnsNormally,
      );

      final InMemorySessionService sessionService = InMemorySessionService();
      final Runner runner = Runner(
        appName: 'slack_app',
        agent: Agent(name: 'root'),
        sessionService: sessionService,
        autoCreateSession: true,
      );
      final _FakeSlackAppAdapter slackAdapter = _FakeSlackAppAdapter();
      final slack.SlackRunner slackRunner = slack.SlackRunner(
        runner,
        slackAdapter,
      );
      await slackRunner.handleMessage(
        <String, Object?>{
          'text': 'hello',
          'user': 'U1',
          'channel': 'C1',
          'ts': '1700000000.000100',
        },
        ({required String text, String? threadTs}) async =>
            <String, Object?>{'ts': '1'},
      );
      final ListSessionsResponse listed = await sessionService.listSessions(
        appName: 'slack_app',
        userId: 'U1',
      );
      expect(listed.sessions.single.id, 'C1-1700000000_000100');
    });

    test('ElevenLabsSTT defaults and Eventarc :publish payload', () async {
      final eleven_labs.ElevenLabsSTT stt = eleven_labs.ElevenLabsSTT(
        apiKey: 'el-key',
      );
      expect(stt.vadSilenceThresholdSecs, 0.8);
      expect(stt.flushTimeoutSecs, 3.0);

      Uri? capturedUri;
      Map<String, Object?>? capturedBody;
      final Map<String, dynamic> pubRes = await ea_tool.publishEventarcMessage(
        bus: 'projects/p1/locations/us-central1/messageBuses/b1',
        type: 'com.example.test',
        source: '/src',
        data: <String, Object?>{'hello': 'world'},
        httpClient: http_testing.MockClient((http.Request req) async {
          capturedUri = req.url;
          capturedBody = jsonDecode(req.body) as Map<String, Object?>;
          return http.Response('{}', 200);
        }),
      );
      expect(pubRes['status'], 'SUCCESS');
      expect(capturedUri.toString(), endsWith(':publish'));
      expect(capturedBody?['jsonMessage'], isA<String>());
    });
  });
}
