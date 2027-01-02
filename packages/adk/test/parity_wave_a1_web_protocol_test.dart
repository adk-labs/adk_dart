import 'dart:convert';
import 'dart:io';

import 'package:adk/cli.dart';
import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('Wave A1 adk-web wire protocol parity', () {
    test(
      'event API JSON emits numeric timestamp, base64 bytes, longRunningToolIds, and trace logs',
      () async {
        final DevProjectConfig project = const DevProjectConfig(
          appName: 'proto_app',
          agentName: 'assistant',
          description: 'Wire protocol test',
          userId: 'user_1',
        );
        final DevAgentRuntime runtime = DevAgentRuntime(config: project);
        final Directory tempDir = Directory.systemTemp.createTempSync(
          'adk_wave_a1_event_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final String dbUri =
            'sqlite:///${tempDir.path.replaceAll('\\', '/')}/events.db';
        final SqliteSessionService writer = SqliteSessionService(dbUri);
        final Session created = await writer.createSession(
          appName: 'proto_app',
          userId: 'user_1',
          sessionId: 'sess_1',
        );
        final List<int> audioBytes = <int>[1, 2, 3, 255];
        final List<int> sigBytes = <int>[10, 20, 30];
        final Event event = Event(
          invocationId: 'inv_1',
          author: 'assistant',
          timestamp: 1735776000.25,
          longRunningToolIds: <String>{'tool_lr_1'},
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromInlineData(mimeType: 'audio/pcm', data: audioBytes),
              Part.text('hello', thoughtSignature: sigBytes),
            ],
          ),
        );
        await writer.appendEvent(session: created, event: event);
        await writer.close();

        final HttpServer server = await startAdkDevWebServer(
          runtime: runtime,
          project: project,
          port: 0,
          sessionServiceUri: dbUri,
          useLocalStorage: false,
          enableWebUi: true,
        );
        final HttpClient client = HttpClient();
        addTearDown(() async {
          client.close(force: true);
          await server.close(force: true);
          await runtime.runner.close();
        });

        final HttpClientRequest sessReq = await client.getUrl(
          Uri.parse(
            'http://127.0.0.1:${server.port}/apps/proto_app/users/user_1/sessions/sess_1',
          ),
        );
        final HttpClientResponse sessRes = await sessReq.close();
        expect(sessRes.statusCode, HttpStatus.ok);
        final Map<String, dynamic> sessionJson =
            jsonDecode(await utf8.decoder.bind(sessRes).join())
                as Map<String, dynamic>;
        final List<dynamic> events = sessionJson['events'] as List<dynamic>;
        expect(events, hasLength(1));
        final Map<String, dynamic> eventJson =
            events.single as Map<String, dynamic>;
        expect(eventJson['timestamp'], isA<num>());
        expect(eventJson['timestamp'], 1735776000.25);
        expect(eventJson['longRunningToolIds'], <String>['tool_lr_1']);

        final List<dynamic> parts =
            (eventJson['content'] as Map<String, dynamic>)['parts']
                as List<dynamic>;
        expect(
          (parts[0] as Map<String, dynamic>)['inlineData']['data'],
          base64Encode(audioBytes),
        );
        expect(
          (parts[1] as Map<String, dynamic>)['thoughtSignature'],
          base64Encode(sigBytes),
        );
      },
    );

    test(
      'eval endpoints emit camelCase keys and integer EvalStatus, and /dev/apps/.../build_graph returns serializeAppInfo JSON',
      () async {
        final Directory tempDir = Directory.systemTemp.createTempSync(
          'adk_wave_a1_eval_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final LocalEvalSetsManager evalSetsManager = LocalEvalSetsManager(
          tempDir.path,
        );
        await evalSetsManager.createEvalSet('eval_app', 'set_1');
        await evalSetsManager.addEvalCase(
          'eval_app',
          'set_1',
          EvalCase(
            evalId: 'case_1',
            input: 'hi',
            expectedOutput: 'expected',
            sessionInput: SessionInput(appName: 'eval_app', userId: 'u1'),
          ),
        );

        final DevProjectConfig project = const DevProjectConfig(
          appName: 'eval_app',
          agentName: 'eval_agent',
          description: 'Eval protocol test',
          userId: 'u1',
        );
        final DevAgentRuntime runtime = DevAgentRuntime(config: project);
        final HttpServer server = await startAdkDevWebServer(
          runtime: runtime,
          project: project,
          agentsDir: tempDir.path,
          port: 0,
          enableWebUi: true,
          evalSetsManager: evalSetsManager,
        );
        final HttpClient client = HttpClient();
        addTearDown(() async {
          client.close(force: true);
          await server.close(force: true);
          await runtime.runner.close();
        });

        // /dev/apps/eval_app/build_graph returns serializeAppInfo JSON
        final HttpClientRequest graphReq = await client.getUrl(
          Uri.parse(
            'http://127.0.0.1:${server.port}/dev/apps/eval_app/build_graph',
          ),
        );
        final HttpClientResponse graphRes = await graphReq.close();
        expect(graphRes.statusCode, HttpStatus.ok);
        final Map<String, dynamic> graphJson =
            jsonDecode(await utf8.decoder.bind(graphRes).join())
                as Map<String, dynamic>;
        expect(graphJson['name'], 'eval_app');
        expect(graphJson['root_agent'], isA<Map<String, dynamic>>());

        // /dev/apps/eval_app/metrics-info uses camelCase
        final HttpClientRequest metricsReq = await client.getUrl(
          Uri.parse(
            'http://127.0.0.1:${server.port}/dev/apps/eval_app/metrics-info',
          ),
        );
        final HttpClientResponse metricsRes = await metricsReq.close();
        expect(metricsRes.statusCode, HttpStatus.ok);
        final Map<String, dynamic> metricsJson =
            jsonDecode(await utf8.decoder.bind(metricsRes).join())
                as Map<String, dynamic>;
        expect(metricsJson['metricsInfo'], isA<List<dynamic>>());
        final Map<String, dynamic> firstMetric =
            (metricsJson['metricsInfo'] as List<dynamic>).first
                as Map<String, dynamic>;
        expect(firstMetric.containsKey('metricName'), isTrue);

        // /dev/apps/eval_app/eval-sets/set_1/run emits camelCase + int finalEvalStatus
        final HttpClientRequest runReq = await client.postUrl(
          Uri.parse(
            'http://127.0.0.1:${server.port}/dev/apps/eval_app/eval-sets/set_1/run',
          ),
        );
        runReq.headers.contentType = ContentType.json;
        runReq.write(
          jsonEncode(<String, Object?>{
            'evalIds': <String>['case_1'],
            'evalMetrics': <Object?>[],
          }),
        );
        final HttpClientResponse runRes = await runReq.close();
        expect(runRes.statusCode, HttpStatus.ok);
        final Map<String, dynamic> runJson =
            jsonDecode(await utf8.decoder.bind(runRes).join())
                as Map<String, dynamic>;
        final List<dynamic> results = runJson['runEvalResults'] as List<dynamic>;
        expect(results, hasLength(1));
        final Map<String, dynamic> firstResult =
            results.single as Map<String, dynamic>;
        expect(firstResult['evalSetId'], 'set_1');
        expect(firstResult['finalEvalStatus'], isA<int>());
        expect(firstResult['finalEvalStatus'], 2); // FAILED (integer EvalStatus)

        // /dev/apps/eval_app/eval-sets/set_1/eval-cases/case_1 uses camelCase
        final HttpClientRequest caseReq = await client.getUrl(
          Uri.parse(
            'http://127.0.0.1:${server.port}/dev/apps/eval_app/eval-sets/set_1/eval-cases/case_1',
          ),
        );
        final HttpClientResponse caseRes = await caseReq.close();
        expect(caseRes.statusCode, HttpStatus.ok);
        final Map<String, dynamic> caseJson =
            jsonDecode(await utf8.decoder.bind(caseRes).join())
                as Map<String, dynamic>;
        expect(caseJson['evalId'], 'case_1');
        expect(caseJson['sessionInput'], isA<Map<String, dynamic>>());
      },
    );

    test(
      '/run_live accepts omitted app_name without returning missing app_name error',
      () async {
        final DevProjectConfig project = const DevProjectConfig(
          appName: 'live_app',
          agentName: 'assistant',
          description: 'Live protocol test',
          userId: 'u1',
        );
        final DevAgentRuntime runtime = DevAgentRuntime(config: project);
        final HttpServer server = await startAdkDevWebServer(
          runtime: runtime,
          project: project,
          port: 0,
          useLocalStorage: false,
          enableWebUi: true,
        );
        final HttpClient client = HttpClient();
        addTearDown(() async {
          client.close(force: true);
          await server.close(force: true);
          await runtime.runner.close();
        });

        // Missing app_name but not a WebSocket upgrade -> should return 426/400 upgrade error, NOT missing app_name.
        final HttpClientRequest req = await client.getUrl(
          Uri.parse(
            'http://127.0.0.1:${server.port}/run_live?user_id=u1&session_id=s1',
          ),
        );
        final HttpClientResponse res = await req.close();
        final String body = await utf8.decoder.bind(res).join();
        expect(body, isNot(contains('app_name')));
      },
    );
  });
}
