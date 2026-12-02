import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  group('GoogleCloudSpeechRestRecognizer', () {
    test('sends REST recognize request with bearer token and parses transcripts', () async {
      late http.Request capturedRequest;
      final MockClient mockClient = MockClient((http.Request request) async {
        capturedRequest = request;
        return http.Response(
          jsonEncode(<String, Object?>{
            'results': <Object?>[
              <String, Object?>{
                'alternatives': <Object?>[
                  <String, Object?>{'transcript': 'hello world', 'confidence': 0.98},
                ],
              },
              <String, Object?>{
                'alternatives': <Object?>[
                  <String, Object?>{'transcript': 'adk dart'},
                ],
              },
            ],
          }),
          200,
        );
      });

      final GoogleCloudSpeechRestRecognizer recognizer =
          GoogleCloudSpeechRestRecognizer(
            accessToken: 'oauth-token-123',
            languageCode: 'ko-KR',
            encoding: 'FLAC',
            sampleRateHertz: 44100,
            httpClient: mockClient,
          );

      final List<String> transcripts = await recognizer.recognize(<int>[1, 2, 3, 4]);
      expect(transcripts, equals(<String>['hello world', 'adk dart']));
      expect(capturedRequest.method, equals('POST'));
      expect(
        capturedRequest.url.toString(),
        equals('https://speech.googleapis.com/v1/speech:recognize'),
      );
      expect(
        capturedRequest.headers['Authorization'],
        equals('Bearer oauth-token-123'),
      );

      final Map<String, Object?> body =
          jsonDecode(capturedRequest.body) as Map<String, Object?>;
      expect(
        body['config'],
        equals(<String, Object?>{
          'encoding': 'FLAC',
          'sampleRateHertz': 44100,
          'languageCode': 'ko-KR',
        }),
      );
      expect(
        body['audio'],
        equals(<String, Object?>{'content': base64Encode(<int>[1, 2, 3, 4])}),
      );
    });

    test('AudioTranscriber.withGoogleCloudSpeech uses apiKey query param', () async {
      late Uri capturedUrl;
      final MockClient mockClient = MockClient((http.Request request) async {
        capturedUrl = request.url;
        return http.Response(
          jsonEncode(<String, Object?>{
            'results': <Object?>[
              <String, Object?>{
                'alternatives': <Object?>[
                  <String, Object?>{'transcript': 'spoken query'},
                ],
              },
            ],
          }),
          200,
        );
      });

      final AudioTranscriber transcriber =
          AudioTranscriber.withGoogleCloudSpeech(
            apiKey: 'speech-api-key',
            httpClient: mockClient,
          );

      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv_speech',
        session: Session(id: 's_1', appName: 'app', userId: 'u_1'),
        agent: LlmAgent(name: 'agent'),
        sessionService: InMemorySessionService(),
        transcriptionCache: <Object?>[
          TranscriptionEntry(
            role: 'user',
            data: InlineData(mimeType: 'audio/wav', data: <int>[9, 8, 7]),
          ),
        ],
      );

      final List<Content> contents = await transcriber.transcribeFile(ctx);
      expect(capturedUrl.queryParameters['key'], equals('speech-api-key'));
      expect(contents, hasLength(1));
      expect(contents.single.parts.single.text, equals('spoken query'));
    });

    test('throws StateError when credentials are missing or HTTP fails', () async {
      final GoogleCloudSpeechRestRecognizer unauthenticated =
          GoogleCloudSpeechRestRecognizer();
      await expectLater(
        unauthenticated.recognize(<int>[1, 2]),
        throwsStateError,
      );

      final MockClient errorClient = MockClient(
        (http.Request _) async => http.Response('Unauthorized', 401),
      );
      final GoogleCloudSpeechRestRecognizer failing =
          GoogleCloudSpeechRestRecognizer(
            apiKey: 'bad',
            httpClient: errorClient,
          );
      await expectLater(failing.recognize(<int>[1, 2]), throwsStateError);
    });
  });

  group('HttpGkeApiClient', () {
    test('executes ConfigMap, Job, watch poll, and Pod logs end-to-end with GkeCodeExecutor', () async {
      final List<String> requests = <String>[];
      int pollCount = 0;

      final MockClient mockClient = MockClient((http.Request request) async {
        requests.add('${request.method} ${request.url.path}');
        expect(request.headers['Authorization'], equals('Bearer k8s-token'));

        if (request.method == 'POST' && request.url.path.endsWith('/configmaps')) {
          return http.Response('{}', 201);
        }
        if (request.method == 'POST' && request.url.path.endsWith('/jobs')) {
          final Map<String, Object?> body =
              jsonDecode(request.body) as Map<String, Object?>;
          final Map<String, Object?> meta =
              body['metadata'] as Map<String, Object?>;
          return http.Response(
            jsonEncode(<String, Object?>{
              'metadata': <String, Object?>{'name': meta['name']},
            }),
            201,
          );
        }
        if (request.method == 'PATCH' && request.url.path.contains('/configmaps/')) {
          return http.Response('{}', 200);
        }
        if (request.method == 'GET' && request.url.path.contains('/jobs/')) {
          pollCount += 1;
          return http.Response(
            jsonEncode(<String, Object?>{
              'status': pollCount == 1
                  ? <String, Object?>{'active': 1}
                  : <String, Object?>{'succeeded': 1},
            }),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path.endsWith('/pods')) {
          return http.Response(
            jsonEncode(<String, Object?>{
              'items': <Object?>[
                <String, Object?>{
                  'metadata': <String, Object?>{'name': 'job-pod-1'},
                },
              ],
            }),
            200,
          );
        }
        if (request.method == 'GET' &&
            request.url.path.endsWith('/pods/job-pod-1/log')) {
          return http.Response('42\n', 200);
        }
        return http.Response('Not found', 404);
      });

      final HttpGkeApiClient apiClient = HttpGkeApiClient(
        apiServer: 'https://kubernetes.default.svc/',
        bearerToken: 'k8s-token',
        httpClient: mockClient,
        pollInterval: Duration.zero,
      );

      final GkeCodeExecutor executor = GkeCodeExecutor(
        namespace: 'adk-ns',
        apiClient: apiClient,
        timeoutSeconds: 10,
      );

      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv_gke',
        session: Session(id: 's_gke', appName: 'app', userId: 'u_1'),
        agent: LlmAgent(name: 'agent'),
        sessionService: InMemorySessionService(),
      );

      final CodeExecutionResult result = await executor.executeCode(
        ctx,
        CodeExecutionInput(code: 'print(6 * 7)'),
      );

      expect(result.stderr, isEmpty);
      expect(result.timedOut, isFalse);
      expect(result.stdout, equals('42\n'));
      expect(pollCount, equals(2));
      expect(
        requests,
        containsAllInOrder(<String>[
          'POST /api/v1/namespaces/adk-ns/configmaps',
          'POST /apis/batch/v1/namespaces/adk-ns/jobs',
          'GET /api/v1/namespaces/adk-ns/pods',
          'GET /api/v1/namespaces/adk-ns/pods/job-pod-1/log',
        ]),
      );
    });

    test('fromEnvironment builds client when Kubernetes host, port, and token exist', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'k8s_token_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final File tokenFile = File(
        '${tempDir.path}${Platform.pathSeparator}token',
      )..writeAsStringSync('sa-token-xyz\n');

      final HttpGkeApiClient? missing = HttpGkeApiClient.fromEnvironment(
        environment: const <String, String>{},
        serviceAccountTokenPath: '${tempDir.path}/nonexistent',
      );
      expect(missing, isNull);

      final HttpGkeApiClient? fromCluster = HttpGkeApiClient.fromEnvironment(
        environment: const <String, String>{
          'KUBERNETES_SERVICE_HOST': '10.0.0.1',
          'KUBERNETES_SERVICE_PORT': '443',
        },
        serviceAccountTokenPath: tokenFile.path,
      );
      expect(fromCluster, isNotNull);
      expect(fromCluster!.apiServer, equals('https://10.0.0.1:443'));
      expect(fromCluster.bearerToken, equals('sa-token-xyz'));
    });
  });
}
