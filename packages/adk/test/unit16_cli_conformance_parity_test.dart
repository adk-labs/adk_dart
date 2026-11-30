import 'dart:convert';
import 'dart:io';

import 'package:adk/adk.dart';
import 'package:test/test.dart';

void main() {
  group('Unit 16 CLI Conformance & Plugins parity', () {
    test(
      'cli/plugins/__init__.dart exports real BasePlugin conformance plugins',
      () {
        final ConformanceRecordingsPlugin recPlugin =
            ConformanceRecordingsPlugin();
        final ConformanceReplayPlugin repPlugin = ConformanceReplayPlugin();
        expect(recPlugin, isA<BasePlugin>());
        expect(repPlugin, isA<BasePlugin>());
        expect(ConformanceRecordings().recordings, isEmpty);
      },
    );

    test(
      'cli/conformance/__init__.dart exposes real YAML models, loaders, validators, and runner',
      () async {
        final Directory tempDir = Directory.systemTemp.createTempSync(
          'u16_cli_conf_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final Directory caseDir = Directory(
          '${tempDir.path}${Platform.pathSeparator}cat${Platform.pathSeparator}case1',
        )..createSync(recursive: true);
        File('${caseDir.path}${Platform.pathSeparator}spec.yaml')
            .writeAsStringSync('''
description: Basic test
agent: test_agent
user_messages:
  - text: hello
''');
        final TestCase loaded = loadTestCase(caseDir.path);
        expect(loaded.category, 'cat');
        expect(loaded.name, 'case1');
        expect(loaded.spec.agent, 'test_agent');
        expect(loaded.spec.userMessages.single.text, 'hello');

        final ComparisonResult eventEq = compareEvents(
          <Map<String, Object?>>[
            <String, Object?>{
              'id': '1',
              'node_info': <String, Object?>{'x': 1},
              'content': <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{'text': 'hi'},
                ],
              },
            },
          ],
          <Map<String, Object?>>[
            <String, Object?>{
              'id': '2',
              'nodeInfo': <String, Object?>{'y': 2},
              'content': <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{'text': 'hi'},
                ],
              },
            },
          ],
        );
        expect(eventEq.passed, isTrue);

        final String md = generateMarkdownReport(
          <ConformanceTestSummary>[
            ConformanceTestSummary(
              totalTests: 1,
              passedTests: 1,
              failedTests: 0,
              streamingMode: StreamingMode.none,
              results: <ConformanceCaseResult>[
                ConformanceCaseResult(
                  category: 'cat',
                  name: 'case1',
                  success: true,
                  description: 'Basic test',
                ),
              ],
            ),
          ],
          versionData: <String, Object?>{'version': '1.2.3'},
        );
        expect(md, contains('# ADK Conformance Report'));
        expect(md, contains('- version: 1.2.3'));
        expect(md, contains('cat/case1'));
      },
    );

    test(
      'buildConformanceRunMessage & updateConformanceFunctionCallNameToIdMap use FIFO and skip partial',
      () {
        final Map<String, List<String>> queueMap = <String, List<String>>{};
        updateConformanceFunctionCallNameToIdMap(
          <Map<String, Object?>>[
            <String, Object?>{
              'partial': true,
              'content': <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{
                    'function_call': <String, Object?>{
                      'name': 'fn',
                      'id': 'partial-id',
                    },
                  },
                ],
              },
            },
            <String, Object?>{
              'content': <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{
                    'function_call': <String, Object?>{
                      'name': 'fn',
                      'id': 'id-1',
                    },
                  },
                  <String, Object?>{
                    'function_call': <String, Object?>{
                      'name': 'fn',
                      'id': 'id-2',
                    },
                  },
                ],
              },
            },
          ],
          queueMap,
        );
        expect(queueMap['fn'], <String>['id-1', 'id-2']);

        final Object? msg = buildConformanceRunMessage(
          UserMessage(
            content: <String, Object?>{
              'role': 'user',
              'parts': <Object?>[
                <String, Object?>{
                  'function_response': <String, Object?>{
                    'name': 'fn',
                    'response': <String, Object?>{'a': 1},
                  },
                },
                <String, Object?>{
                  'function_response': <String, Object?>{
                    'name': 'fn',
                    'response': <String, Object?>{'a': 2},
                  },
                },
              ],
            },
          ),
          queueMap,
        );
        final List<Object?> parts =
            ((msg! as Map<String, Object?>)['parts']! as List<Object?>);
        expect(
          ((parts[0]! as Map)['function_response'] as Map)['id'],
          'id-1',
        );
        expect(
          ((parts[1]! as Map)['function_response'] as Map)['id'],
          'id-2',
        );
        expect(queueMap['fn'], isEmpty);
      },
    );

    test(
      'AdkWebServerClient supports timeout, updateSession, artifact metadata, and incremental runAgent',
      () async {
        final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest request) async {
          final String path = request.uri.path;
          if (request.method == 'PATCH' &&
              path.endsWith('/sessions/s1')) {
            request.response.statusCode = 200;
            request.response.write(jsonEncode(<String, Object?>{'id': 's1'}));
          } else if (request.method == 'GET' &&
              path.endsWith('/versions/2/metadata')) {
            request.response.statusCode = 200;
            request.response.write(jsonEncode(<String, Object?>{'version': 2}));
          } else if (request.method == 'GET' &&
              path.endsWith('/versions/metadata')) {
            request.response.statusCode = 200;
            request.response.write(
              jsonEncode(<Object?>[
                <String, Object?>{'version': 1},
                <String, Object?>{'version': 2},
              ]),
            );
          } else if (request.method == 'POST' && path == '/run_sse') {
            final String body = await utf8.decoder.bind(request).join();
            final Map<String, Object?> decoded =
                jsonDecode(body) as Map<String, Object?>;
            expect(
              (decoded['state_delta'] as Map)['_adk_replay_config'],
              <String, Object?>{
                'dir': '/tmp/case',
                'user_message_index': 0,
                'streaming_mode': 'sse',
              },
            );
            request.response.statusCode = 200;
            request.response.write('data: {"author":"a"}\n\n');
          } else {
            request.response.statusCode = 404;
          }
          await request.response.close();
        });

        final AdkWebServerClient client = AdkWebServerClient(
          Uri.parse('http://127.0.0.1:${server.port}'),
          timeout: const Duration(seconds: 5),
        );
        addTearDown(client.close);

        final Map<String, Object?> updated = await client.updateSession(
          appName: 'app',
          userId: 'u',
          sessionId: 's1',
          stateDelta: <String, Object?>{'k': 'v'},
        );
        expect(updated['id'], 's1');

        final Map<String, Object?> verMeta = await client
            .getArtifactVersionMetadata(
              appName: 'app',
              userId: 'u',
              sessionId: 's1',
              artifactName: 'doc.txt',
              version: 2,
            );
        expect(verMeta['version'], 2);

        final List<Map<String, Object?>> versions = await client
            .listArtifactVersionsMetadata(
              appName: 'app',
              userId: 'u',
              sessionId: 's1',
              artifactName: 'doc.txt',
            );
        expect(versions, hasLength(2));

        final List<Map<String, Object?>> events = await client
            .runAgent(
              appName: 'app',
              userId: 'u',
              sessionId: 's1',
              streaming: true,
              mode: 'replay',
              testCaseDir: '/tmp/case',
              userMessageIndex: 0,
            )
            .toList();
        expect(events.single['author'], 'a');
      },
    );

    test('adk conformance test returns exit code 1 when 0 tests ran', () async {
      final Directory emptyDir = Directory.systemTemp.createTempSync(
        'u16_empty_conf_',
      );
      addTearDown(() => emptyDir.deleteSync(recursive: true));

      final int code = await runAdkCli(<String>[
        'conformance',
        'test',
        emptyDir.path,
      ]);
      expect(code, 1);
    });
  });
}
