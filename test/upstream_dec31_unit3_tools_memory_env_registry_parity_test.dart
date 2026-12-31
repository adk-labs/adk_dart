import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/tools/bigquery/client.dart' as bq_client;
import 'package:adk_dart/src/tools/bigquery/metadata_tool.dart' as bq_metadata;
import 'package:adk_dart/src/tools/environment/base_environment_io.dart'
    as env_io;
import 'package:adk_dart/src/tools/environment/base_environment_stub.dart'
    as env_stub;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class _RecordingRagClient implements VertexAiRagClient {
  @override
  Future<VertexAiRagRetrievalResponse> retrievalQuery({
    required String text,
    List<VertexRagStoreRagResource>? ragResources,
    List<String>? ragCorpora,
    int? similarityTopK,
    double? vectorDistanceThreshold,
  }) async {
    return VertexAiRagRetrievalResponse();
  }

  @override
  Future<void> uploadFile({
    required String corpusName,
    required String text,
    required String displayName,
  }) async {}
}

class _FakeDatasetItem implements bq_client.BigQueryDatasetListItem {
  _FakeDatasetItem(this.datasetId);

  @override
  final String datasetId;
}

class _FakeTableItem implements bq_client.BigQueryTableListItem {
  _FakeTableItem(this.tableId);

  @override
  final String tableId;
}

class _FakeResourceInfo implements bq_client.BigQueryResourceInfo {
  _FakeResourceInfo(this._payload);

  final Map<String, Object?> _payload;

  @override
  Map<String, Object?> toApiRepr() => _payload;
}

class _FakeJobInfo implements bq_client.BigQueryJobInfo {
  _FakeJobInfo(this.properties);

  @override
  final Map<String, Object?> properties;
}

class _RecordingBigQueryClient implements bq_client.BigQueryClient {
  final Map<String, bq_client.BigQueryRequestOptions?> optionsByMethod =
      <String, bq_client.BigQueryRequestOptions?>{};

  @override
  FutureOr<Iterable<bq_client.BigQueryDatasetListItem>> listDatasets(
    String projectId,
  ) {
    optionsByMethod['listDatasets'] = bq_client.currentBigQueryRequestOptions();
    return <_FakeDatasetItem>[_FakeDatasetItem('ds1')];
  }

  @override
  FutureOr<bq_client.BigQueryResourceInfo> getDataset(
    bq_client.BigQueryDatasetReference reference,
  ) {
    optionsByMethod['getDataset'] = bq_client.currentBigQueryRequestOptions();
    return _FakeResourceInfo(<String, Object?>{'id': reference.datasetId});
  }

  @override
  FutureOr<Iterable<bq_client.BigQueryTableListItem>> listTables(
    bq_client.BigQueryDatasetReference reference,
  ) {
    optionsByMethod['listTables'] = bq_client.currentBigQueryRequestOptions();
    return <_FakeTableItem>[_FakeTableItem('tbl1')];
  }

  @override
  FutureOr<bq_client.BigQueryResourceInfo> getTable(
    bq_client.BigQueryTableReference reference,
  ) {
    optionsByMethod['getTable'] = bq_client.currentBigQueryRequestOptions();
    return _FakeResourceInfo(<String, Object?>{'id': reference.tableId});
  }

  @override
  FutureOr<bq_client.BigQueryJobInfo> getJob(String jobId) {
    optionsByMethod['getJob'] = bq_client.currentBigQueryRequestOptions();
    return _FakeJobInfo(<String, Object?>{'jobId': jobId});
  }

  @override
  FutureOr<bq_client.BigQueryQueryJob> query({
    required String query,
    required String project,
    required bq_client.BigQueryQueryJobConfig jobConfig,
  }) => throw UnimplementedError();

  @override
  FutureOr<Iterable<Map<String, Object?>>> queryAndWait({
    required String query,
    required String project,
    required bq_client.BigQueryQueryJobConfig jobConfig,
    required int maxResults,
  }) => throw UnimplementedError();
}

void main() {
  group('upstream dec31 unit3 parity', () {
    test(
      'c2c919ea9: VertexAiRagMemoryService defaults to 60s HTTP timeout and RestVertexAiRagClient honors httpOptions',
      () async {
        expect(defaultVertexAiRagHttpTimeoutMs, 60000);

        HttpOptions? capturedOptions;
        String? capturedProject;
        String? capturedLocation;
        final VertexAiRagMemoryService memory = VertexAiRagMemoryService(
          ragCorpus: 'projects/proj-x/locations/us-central1/ragCorpora/c1',
          environment: const <String, String>{},
          ragClientWithOptionsFactory:
              ({String? project, String? location, HttpOptions? httpOptions}) {
                capturedProject = project;
                capturedLocation = location;
                capturedOptions = httpOptions;
                return _RecordingRagClient();
              },
        );
        expect(memory.httpOptions.timeout, defaultVertexAiRagHttpTimeoutMs);
        await memory.searchMemory(appName: 'app', userId: 'u', query: 'hello');
        expect(capturedProject, 'proj-x');
        expect(capturedLocation, 'us-central1');
        expect(capturedOptions?.timeout, 60000);

        // Explicit custom HttpOptions override propagates to both factory and REST client.
        final MockClient slowClient = MockClient((http.Request request) async {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          return http.Response(jsonEncode(<String, Object?>{}), 200);
        });
        final RestVertexAiRagClient rest = RestVertexAiRagClient(
          project: 'proj-x',
          location: 'us-central1',
          httpOptions: HttpOptions(timeout: 40),
          accessTokenProvider: () async => 'token',
          httpClient: slowClient,
        );
        await expectLater(
          () => rest.retrievalQuery(
            text: 'q',
            ragCorpora: <String>[
              'projects/proj-x/locations/us-central1/ragCorpora/c1',
            ],
          ),
          throwsA(isA<TimeoutException>()),
        );
        await expectLater(
          () => rest.uploadFile(
            corpusName: 'projects/proj-x/locations/us-central1/ragCorpora/c1',
            displayName: 'doc',
            text: 'body',
          ),
          throwsA(isA<TimeoutException>()),
        );
      },
    );

    test(
      '878de7baf: AgentRegistry renames reserved agent name "user" to "agent_user"',
      () async {
        // Both stored A2A_AGENT_CARD and displayName fallback branches.
        final AgentRegistry cardRegistry = AgentRegistry(
          projectId: 'p',
          location: 'global',
          authHeadersProvider: () async => <String, String>{
            'Authorization': 'Bearer t',
          },
          httpGetProvider:
              (Uri uri, {required Map<String, String> headers}) async {
                if (uri.path.endsWith('/bindings')) {
                  return AgentRegistryHttpResponse(
                    statusCode: 200,
                    body: <String, Object?>{'bindings': <Object?>[]},
                  );
                }
                return AgentRegistryHttpResponse(
                  statusCode: 200,
                  body: <String, Object?>{
                    'card': <String, Object?>{
                      'type': 'A2A_AGENT_CARD',
                      'content': <String, Object?>{
                        'name': 'user',
                        'description': 'desc',
                        'url': 'https://example.com/a2a',
                        'version': '1.0.0',
                        'skills': <Object?>[],
                        'capabilities': <String, Object?>{},
                      },
                    },
                  },
                );
              },
        );
        final RemoteA2aAgent cardAgent = await cardRegistry.getRemoteA2aAgent(
          'projects/p/locations/global/agents/a1',
        );
        expect(cardAgent.name, 'agent_user');

        final AgentRegistry displayRegistry = AgentRegistry(
          projectId: 'p',
          location: 'global',
          authHeadersProvider: () async => <String, String>{
            'Authorization': 'Bearer t',
          },
          httpGetProvider:
              (Uri uri, {required Map<String, String> headers}) async {
                if (uri.path.endsWith('/bindings')) {
                  return AgentRegistryHttpResponse(
                    statusCode: 200,
                    body: <String, Object?>{'bindings': <Object?>[]},
                  );
                }
                return AgentRegistryHttpResponse(
                  statusCode: 200,
                  body: <String, Object?>{
                    'displayName': '用户 user',
                    'description': 'desc',
                    'version': '1.0.0',
                    'protocols': <Map<String, Object?>>[
                      <String, Object?>{
                        'type': 'A2A_AGENT',
                        'interfaces': <Map<String, Object?>>[
                          <String, Object?>{
                            'url': 'https://example.com/a2a',
                            'protocolBinding': 'HTTP_JSON',
                          },
                        ],
                      },
                    ],
                  },
                );
              },
        );
        final RemoteA2aAgent displayAgent = await displayRegistry
            .getRemoteA2aAgent('projects/p/locations/global/agents/a2');
        expect(displayAgent.name, 'agent_user');
      },
    );

    test(
      '0808b32e0: loadWebPage shares one fetch budget across resolved addresses',
      () async {
        DateTime fakeNow = DateTime.utc(2026, 12, 31, 0, 0, 0);
        int connectAttempts = 0;

        final String result = await loadWebPageWithHooks(
          'http://example.com/slow',
          timeout: const Duration(seconds: 30),
          maxFetchDuration: const Duration(seconds: 90),
          clock: () => fakeNow,
          lookupAddresses: (String host, Duration timeout) async =>
              <InternetAddress>[
                InternetAddress('93.184.216.34'),
                InternetAddress('93.184.216.35'),
              ],
          connectAddress:
              (InternetAddress address, int port, Duration attemptTimeout) async {
                connectAttempts += 1;
                if (connectAttempts == 1) {
                  // Exhaust the entire 90s budget during the first address attempt.
                  fakeNow = fakeNow.add(const Duration(seconds: 91));
                  throw const SocketException('first address stalled');
                }
                throw StateError('second address must not be attempted');
              },
        );
        expect(connectAttempts, 1);
        expect(result, contains('Failed to fetch URL'));
      },
    );

    test(
      '0808b32e0: loadWebPage enforces shared budget across streamed body reads',
      () async {
        final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() async => server.close(force: true));
        server.listen((HttpRequest request) async {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.html
            ..bufferOutput = false;
          request.response.write('<html><body>first chunk ');
          await request.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 120));
          request.response.write('second chunk of many words here</body></html>');
          await request.response.close();
        });

        final String result = await loadWebPageWithHooks(
          'http://${server.address.host}:${server.port}/drip',
          timeout: const Duration(seconds: 5),
          maxFetchDuration: const Duration(milliseconds: 60),
          allowPrivateAddresses: true,
        );
        expect(result, contains('timed out reading response body'));
      },
    );

    test(
      'ff01fdb2c: resolveSandboxPath normalizes FileSystemEntity and Uri backslashes only',
      () {
        final File winEntity = File(r'sub\dir\file.txt');
        expect(
          env_io.resolveSandboxPath(winEntity, workspaceRoot: '/workspace'),
          '/workspace/sub/dir/file.txt',
        );
        expect(
          () => env_io.resolveSandboxPath(
            File(r'sub\..\..\outside.txt'),
            workspaceRoot: '/workspace',
          ),
          throwsArgumentError,
        );

        final Uri winUri = Uri(path: r'sub\file.txt');
        expect(
          env_io.resolveSandboxPath(winUri, workspaceRoot: '/workspace'),
          '/workspace/sub/file.txt',
        );
        expect(
          env_stub.resolveSandboxPath(winUri, workspaceRoot: '/workspace'),
          '/workspace/sub/file.txt',
        );

        // Raw strings preserve literal backslashes on POSIX.
        expect(
          env_io.resolveSandboxPath(
            r'dir\literal.txt',
            workspaceRoot: '/workspace',
          ),
          r'/workspace/dir\literal.txt',
        );
        expect(
          env_stub.resolveSandboxPath(
            r'dir\literal.txt',
            workspaceRoot: '/workspace',
          ),
          r'/workspace/dir\literal.txt',
        );
      },
    );

    test(
      '398cd23bf: BigQuery metadata tools apply 60s timeout and 120s retry deadline via Zone',
      () async {
        final _RecordingBigQueryClient fakeClient = _RecordingBigQueryClient();
        bq_client.setBigQueryClientFactory(({
          required String? project,
          required Object credentials,
          String? location,
          required List<String> userAgent,
        }) => fakeClient);
        addTearDown(bq_client.resetBigQueryClientFactory);

        expect(bq_client.currentBigQueryRequestOptions(), isNull);
        final Object settings = <String, Object?>{};
        await bq_metadata.listDatasetIds(
          projectId: 'p',
          credentials: Object(),
          settings: settings,
        );
        await bq_metadata.getDatasetInfo(
          projectId: 'p',
          datasetId: 'ds1',
          credentials: Object(),
          settings: settings,
        );
        await bq_metadata.listTableIds(
          projectId: 'p',
          datasetId: 'ds1',
          credentials: Object(),
          settings: settings,
        );
        await bq_metadata.getTableInfo(
          projectId: 'p',
          datasetId: 'ds1',
          tableId: 'tbl1',
          credentials: Object(),
          settings: settings,
        );
        await bq_metadata.getJobInfo(
          projectId: 'p',
          jobId: 'job1',
          credentials: Object(),
          settings: settings,
        );
        expect(bq_client.currentBigQueryRequestOptions(), isNull);

        for (final String method in const <String>[
          'listDatasets',
          'getDataset',
          'listTables',
          'getTable',
          'getJob',
        ]) {
          final bq_client.BigQueryRequestOptions? opts =
              fakeClient.optionsByMethod[method];
          expect(opts, isNotNull, reason: 'missing options for $method');
          expect(
            opts!.timeout,
            const Duration(seconds: 60),
            reason: 'wrong timeout for $method',
          );
          expect(
            opts.retryDeadline,
            const Duration(seconds: 120),
            reason: 'wrong retryDeadline for $method',
          );
        }
      },
    );
  });
}
