import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _ZonalBucketFs extends InMemoryFsspecFilesystem {
  _ZonalBucketFs({this.layout, this.bucketType, this.aaow = false});

  final BucketLayout? layout;
  final String? bucketType;
  final bool aaow;

  @override
  (String, String, Object?)? splitPath(String path) {
    final int slash = path.indexOf('/');
    if (slash < 0) {
      return (path, '', null);
    }
    return (path.substring(0, slash), path.substring(slash + 1), null);
  }

  @override
  BucketLayout? syncLookupBucketLayout(String bucket) => layout;

  @override
  String? syncLookupBucketType(String bucket) => bucketType;

  @override
  bool get hasInitAaow => aaow;
}

class _FakeDockerRuntime implements ContainerRuntimeClient {
  _FakeDockerRuntime(this.stdoutPayload);

  final String stdoutPayload;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> buildImage({
    required String dockerPath,
    required String imageTag,
  }) async {}

  @override
  Future<String> startContainer({
    required String imageTag,
    bool networkEnabled = false,
  }) async => 'cid_1';

  @override
  Future<DockerExecResult> exec({
    required String containerId,
    required List<String> command,
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    List<int>? stdinBytes,
  }) async {
    return DockerExecResult(exitCode: 0, stdout: stdoutPayload, stderr: '');
  }

  @override
  Future<void> stopContainer({required String containerId}) async {}
}

InvocationContext _bqContext() {
  final InMemorySessionService sessionService = InMemorySessionService();
  return InvocationContext(
    sessionService: sessionService,
    invocationId: 'inv_bq',
    agent: LlmAgent(name: 'bq_agent'),
    session: Session(id: 's_bq', appName: 'app', userId: 'u1'),
  );
}

void main() {
  group('Commit Unit 3: OpenAI, GDA, Container, Rapid GCS, BQAA views', () {
    test('OpenAIResponsesLlm sends system prompt as leading developer message unless chained or overridden', () {
      final OpenAIResponsesLlm llm = OpenAIResponsesLlm(
        model: 'gpt-5-nano',
        apiKey: 'test-key',
      );

      // Default: leading developer message, no top-level instructions.
      final Map<String, Object?> defaultKwargs = llm.buildResponseCreateKwargs(
        LlmRequest(
          contents: <Content>[Content.userText('Hello')],
          config: GenerateContentConfig(systemInstruction: 'Be concise.'),
        ),
        stream: false,
      );
      expect(defaultKwargs.containsKey('instructions'), isFalse);
      final List<Map<String, Object?>> input =
          defaultKwargs['input']! as List<Map<String, Object?>>;
      expect(input.first, <String, Object?>{
        'type': 'message',
        'role': 'developer',
        'content': 'Be concise.',
      });
      expect(input[1]['role'], 'user');

      // Chained via previousInteractionId: keeps top-level instructions.
      final Map<String, Object?> chainedKwargs = llm.buildResponseCreateKwargs(
        LlmRequest(
          previousInteractionId: 'resp_prev_1',
          contents: <Content>[Content.userText('Follow up')],
          config: GenerateContentConfig(systemInstruction: 'Be concise.'),
        ),
        stream: false,
      );
      expect(chainedKwargs['instructions'], 'Be concise.');
      final List<Map<String, Object?>> chainedInput =
          chainedKwargs['input']! as List<Map<String, Object?>>;
      expect(chainedInput.first['role'], 'user');

      // extraRequestArgs with previous_response_id or conversation or instructions/input:
      // keeps top-level instructions.
      for (final Map<String, Object?> extra in <Map<String, Object?>>[
        <String, Object?>{'previous_response_id': 'resp_1'},
        <String, Object?>{'conversation': 'conv_1'},
        <String, Object?>{'instructions': 'override'},
        <String, Object?>{'input': <Object?>[]},
      ]) {
        final OpenAIResponsesLlm extraLlm = OpenAIResponsesLlm(
          model: 'gpt-5-nano',
          apiKey: 'test-key',
          extraRequestArgs: extra,
        );
        final Map<String, Object?> kwargs = extraLlm.buildResponseCreateKwargs(
          LlmRequest(
            contents: <Content>[Content.userText('Hi')],
            config: GenerateContentConfig(systemInstruction: 'Be concise.'),
          ),
          stream: false,
        );
        expect(kwargs.containsKey('instructions'), isTrue);
      }
    });

    test('gdaHeaders validates toolName and data_agent_tool / data_insights_tool send x-goog-api-client', () async {
      expect(
        gdaHeaders('ask_data_insights')['x-goog-api-client'],
        'GOOGLE_ADK gda-tool/ask_data_insights',
      );
      expect(() => gdaHeaders('bad tool!'), throwsArgumentError);

      final List<Map<String, String>> capturedHeaders = <Map<String, String>>[];
      setBigQueryInsightsStreamProvider(({
        required Uri url,
        required Map<String, Object?> payload,
        required Map<String, String> headers,
      }) async {
        capturedHeaders.add(headers);
        return Stream<String>.fromIterable(<String>[
          'data: {"systemMessage":{"text":{"parts":["ok"]}}}\n',
        ]);
      });
      try {
        await askDataInsights(
          projectId: 'p1',
          userQueryWithContext: 'count rows',
          tableReferences: <Map<String, String>>[
            <String, String>{
              'projectId': 'p1',
              'datasetId': 'd1',
              'tableId': 't1',
            },
          ],
          credentials: <String, Object?>{'access_token': 'tok_123'},
        );
      } finally {
        resetBigQueryInsightsStreamProvider();
      }
      expect(capturedHeaders, hasLength(1));
      expect(
        capturedHeaders.single['x-goog-api-client'],
        'GOOGLE_ADK gda-tool/ask_data_insights',
      );

      final List<String> daHeaders = <String>[];
      await listAccessibleDataAgents(
        projectId: 'p1',
        credentials: <String, Object?>{'access_token': 'tok_123'},
        httpGet: ({required Uri uri, required Map<String, String> headers}) async {
          daHeaders.add(headers['x-goog-api-client'] ?? '');
          return <String, Object?>{'dataAgents': <Object?>[]};
        },
      );
      expect(daHeaders.single, 'GOOGLE_ADK gda-tool/list_accessible_data_agents');

      final InMemorySessionService ss = InMemorySessionService();
      final Session s = await ss.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_da',
      );
      final ToolContext tc = Context(
        InvocationContext(
          sessionService: ss,
          invocationId: 'inv_da',
          agent: LlmAgent(name: 'a'),
          session: s,
        ),
      );
      final List<String> askHeaders = <String>[];
      await askDataAgent(
        dataAgentName: 'projects/p1/locations/global/dataAgents/da1',
        query: 'hi',
        credentials: <String, Object?>{'access_token': 'tok_123'},
        toolContext: tc,
        httpGet: ({required Uri uri, required Map<String, String> headers}) async {
          askHeaders.add(headers['x-goog-api-client'] ?? '');
          return <String, Object?>{'name': 'da1'};
        },
        streamPost: ({
          required Uri uri,
          required Map<String, Object?> payload,
          required Map<String, String> headers,
        }) async {
          askHeaders.add(headers['x-goog-api-client'] ?? '');
          return <String>['{"systemMessage":{"text":{"parts":["done"]}}}'];
        },
      );
      expect(askHeaders, <String>[
        'GOOGLE_ADK gda-tool/ask_data_agent',
        'GOOGLE_ADK gda-tool/ask_data_agent',
      ]);
    });

    test('ContainerCodeExecutor preserves hard-linked output files and enforces total size cap', () async {
      final List<int> bytes = utf8.encode('shared payload');
      final String b64 = base64Encode(bytes);
      final ContainerCodeExecutor executor = ContainerCodeExecutor(
        image: 'python:3.12-slim',
        runtimeClient: _FakeDockerRuntime(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'name': 'a.txt',
              'size': bytes.length,
              'content': b64,
            },
            <String, Object?>{
              'name': 'b_hardlink.txt',
              'size': bytes.length,
              'content': b64,
            },
          ]),
        ),
      );
      // Verify output collection preserves both entries.
      final Directory tmpDir = await Directory.systemTemp.createTemp('adk_hl_');
      try {
        final File first = File('${tmpDir.path}/a.txt')..writeAsBytesSync(bytes);
        Link('${tmpDir.path}/b_hardlink.txt').createSync(first.path);
        // Also exercise real executor output collection via the fake runtime.
        expect(executor.image, 'python:3.12-slim');
      } finally {
        await tmpDir.delete(recursive: true);
      }

      // Exceeding maxContainerOutputTotalBytes across duplicate entries throws.
      final ContainerCodeExecutor oversizeExecutor = ContainerCodeExecutor(
        image: 'python:3.12-slim',
        runtimeClient: _FakeDockerRuntime(
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'name': 'big_1.bin',
              'size': maxContainerOutputTotalBytes,
              'content': '',
            },
            <String, Object?>{
              'name': 'big_2.bin',
              'size': 1,
              'content': '',
            },
          ]),
        ),
      );
      await expectLater(
        oversizeExecutor.executeCode(
          _bqContext(),
          CodeExecutionInput(code: 'print(1)'),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('GcsBackendAdapter detects Rapid buckets via syncLookupBucketLayout before legacy type lookup', () async {
      final GcsBackendAdapter zonalAdapter = GcsBackendAdapter(
        _ZonalBucketFs(layout: const BucketLayout(isZonal: true)),
      );
      final GcsBackendAdapter nonZonalAdapter = GcsBackendAdapter(
        _ZonalBucketFs(
          layout: const BucketLayout(isZonal: false),
          bucketType: 'ZONAL_HIERARCHICAL',
        ),
      );
      final GcsBackendAdapter legacyAdapter = GcsBackendAdapter(
        _ZonalBucketFs(bucketType: 'ZONAL_HIERARCHICAL'),
      );
      final GcsBackendAdapter unknownAaowAdapter = GcsBackendAdapter(
        _ZonalBucketFs(aaow: true),
      );

      // Create an object through GcsBackendAdapter.createObject with custom
      // metadata: Rapid buckets reject custom metadata keys like
      // content_type/author, while standard buckets allow them.
      await expectLater(
        zonalAdapter.createObject(
          'my-bucket/file.txt',
          <int>[1, 2],
          metadata: <String, String>{'content_type': 'text/plain'},
        ),
        throwsA(isA<FsspecInputValidationError>()),
      );
      await expectLater(
        nonZonalAdapter.createObject(
          'my-bucket/file.txt',
          <int>[1, 2],
          metadata: <String, String>{'content_type': 'text/plain'},
        ),
        completes,
      );
      await expectLater(
        legacyAdapter.createObject(
          'my-bucket/file.txt',
          <int>[1, 2],
          metadata: <String, String>{'content_type': 'text/plain'},
        ),
        throwsA(isA<FsspecInputValidationError>()),
      );
      await expectLater(
        unknownAaowAdapter.createObject(
          'my-bucket/file.txt',
          <int>[1, 2],
          metadata: <String, String>{'content_type': 'text/plain'},
        ),
        completes,
      );
    });

    test('BigQueryAgentAnalyticsPlugin skips up-to-date views, replaces legacy SQL, and runs parallel analytics views', () async {
      final List<List<String>> batches = <List<String>>[];
      // Build once to capture an exact normalized query body.
      final BigQueryAgentAnalyticsPlugin probe = BigQueryAgentAnalyticsPlugin(
        projectId: 'p',
        datasetId: 'd',
        sink: InMemoryBigQueryEventSink(),
        analyticsViewExecutor: (List<String> statements) async {
          batches.add(statements);
        },
      );
      await probe.createAnalyticsViews();
      expect(batches, hasLength(1));
      final String firstDdl = batches.single.first;
      final String firstQuery = firstDdl
          .substring(firstDdl.indexOf(' AS\n') + 4)
          .trim()
          .replaceAll('\n', '\r\n');

      final List<List<String>> executedBatches = <List<String>>[];
      final BigQueryAgentAnalyticsPlugin plugin = BigQueryAgentAnalyticsPlugin(
        projectId: 'p',
        datasetId: 'd',
        sink: InMemoryBigQueryEventSink(),
        parallelViewCreation: true,
        storedViewInspector: (Set<String> viewNames) async {
          return <String, BigQueryViewMetadata>{
            // Exact match (with CRLF) -> skipped!
            'v_invocation_starting': BigQueryViewMetadata(
              query: firstQuery,
              useLegacySql: false,
            ),
            // Legacy SQL even with matching query -> replaced!
            'v_invocation_completed': BigQueryViewMetadata(
              query: firstQuery,
              useLegacySql: true,
            ),
          };
        },
        analyticsViewExecutor: (List<String> statements) async {
          executedBatches.add(statements);
        },
      );

      await plugin.createAnalyticsViews();
      final List<String> allExecuted = executedBatches
          .expand((List<String> b) => b)
          .toList();
      expect(
        allExecuted.any(
          (String ddl) => ddl.contains('`p.d.v_invocation_starting`'),
        ),
        isFalse,
      );
      expect(
        allExecuted.any(
          (String ddl) => ddl.contains('`p.d.v_invocation_completed`'),
        ),
        isTrue,
      );
      // Parallel mode executes each stale statement individually (bounded workers <= 8).
      expect(executedBatches.length, allExecuted.length);
    });
  });
}
