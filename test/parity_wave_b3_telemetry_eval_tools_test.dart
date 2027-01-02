import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  group('Wave B3 telemetry, eval, TTS, and GEPA parity', () {
    test('OtlpMetricExporter posts resourceMetrics JSON with custom Authorization header', () async {
      Uri? seenUri;
      Map<String, String>? seenHeaders;
      Map<String, Object?>? seenBody;
      final OtlpMetricExporter exporter = OtlpMetricExporter(
        endpoint: 'https://otel.example/v1/metrics',
        headers: const <String, String>{'authorization': 'Bearer otel-tok'},
        httpPost: (Uri uri, Map<String, String> headers, List<int> body) async {
          seenUri = uri;
          seenHeaders = headers;
          seenBody = (jsonDecode(utf8.decode(body)) as Map)
              .cast<String, Object?>();
        },
      );
      await exporter.exportPayload(<String, Object?>{
        'resource': <String, Object?>{},
      });
      expect(seenUri.toString(), 'https://otel.example/v1/metrics');
      expect(seenHeaders?['authorization'], 'Bearer otel-tok');
      expect(seenBody?['resourceMetrics'], isA<List>());
    });

    test('CloudMonitoringMetricsExporter and CloudLoggingExporter post to real GCP REST endpoints', () async {
      final List<(String, String?)> seen = <(String, String?)>[];
      final MockClient mock = MockClient((http.Request req) async {
        seen.add((req.url.toString(), req.headers['authorization']));
        return http.Response('{}', 200);
      });
      final CloudMonitoringMetricsExporter metrics =
          CloudMonitoringMetricsExporter(
            projectId: 'proj-1',
            httpClient: mock,
            accessTokenProvider: () async => 'mon-tok',
          );
      await metrics.exportTimeSeries(<Map<String, Object?>>[
        <String, Object?>{'metric': <String, Object?>{'type': 'custom'}},
      ]);

      final CloudLoggingExporter logs = CloudLoggingExporter(
        projectId: 'proj-1',
        defaultLogName: 'adk-log',
        httpClient: mock,
        accessTokenProvider: () async => 'log-tok',
      );
      await logs.exportEntries(<Map<String, Object?>>[
        <String, Object?>{'textPayload': 'hello'},
      ]);

      expect(seen, <(String, String?)>[
        (
          'https://monitoring.googleapis.com/v3/projects/proj-1/timeSeries',
          'Bearer mon-tok',
        ),
        (
          'https://logging.googleapis.com/v2/entries:write',
          'Bearer log-tok',
        ),
      ]);
    });

    test('HttpGcsStorageStore supports bucketExists, uploadText, downloadText, and listBlobNames', () async {
      final Map<String, String> blobs = <String, String>{};
      final MockClient mock = MockClient((http.Request req) async {
        if (req.method == 'GET' && req.url.path == '/storage/v1/b/my-bucket') {
          return http.Response('{}', 200);
        }
        if (req.method == 'POST' &&
            req.url.path == '/upload/storage/v1/b/my-bucket/o') {
          blobs[req.url.queryParameters['name']!] = utf8.decode(req.bodyBytes);
          return http.Response('{}', 200);
        }
        if (req.method == 'GET' &&
            req.url.path == '/storage/v1/b/my-bucket/o' &&
            req.url.queryParameters['prefix'] == 'app/') {
          return http.Response(
            jsonEncode(<String, Object?>{
              'items': <Object?>[
                for (final String k in blobs.keys)
                  <String, Object?>{'name': k},
              ],
            }),
            200,
          );
        }
        if (req.method == 'GET' &&
            req.url.queryParameters['alt'] == 'media') {
          final String name = Uri.decodeComponent(
            req.url.path.split('/o/').last,
          );
          final String? val = blobs[name];
          return val == null
              ? http.Response('', 404)
              : http.Response(val, 200);
        }
        return http.Response('', 404);
      });
      final HttpGcsStorageStore store = HttpGcsStorageStore(
        httpClient: mock,
        accessTokenProvider: () async => 'gcs-tok',
      );
      expect(await store.bucketExists('my-bucket'), isTrue);
      await store.uploadText('my-bucket', 'app/a.json', '{"ok":true}');
      expect(await store.downloadText('my-bucket', 'app/a.json'), '{"ok":true}');
      expect(await store.listBlobNames('my-bucket', prefix: 'app/'), <String>[
        'app/a.json',
      ]);
    });

    test('HttpCloudTtsClient calls Cloud TTS REST synthesize and decodes base64 audio', () async {
      final MockClient mock = MockClient((http.Request req) async {
        expect(
          req.url.toString(),
          'https://texttospeech.googleapis.com/v1/text:synthesize',
        );
        expect(req.headers['authorization'], 'Bearer tts-tok');
        final Map<Object?, Object?> payload =
            jsonDecode(req.body) as Map<Object?, Object?>;
        expect((payload['input'] as Map)['text'], 'Hello');
        return http.Response(
          jsonEncode(<String, Object?>{
            'audioContent': base64Encode(<int>[1, 2, 3, 4]),
          }),
          200,
        );
      });
      final HttpCloudTtsClient client = HttpCloudTtsClient(
        httpClient: mock,
        accessTokenProvider: () async => 'tts-tok',
      );
      final List<int> bytes = await client.synthesizeSpeech(
        const CloudTtsSynthesisRequest(
          text: 'Hello',
          voiceName: 'en-US-Studio-O',
          languageCode: 'en-US',
          audioEncoding: 'LINEAR16',
          speakingRate: 1.0,
          pitch: 0.0,
        ),
      );
      expect(bytes, <int>[1, 2, 3, 4]);
    });

    test('performVertexAiEvalRest throws on HTTP error instead of fabricating scores', () async {
      final MockClient failClient = MockClient(
        (http.Request _) async => http.Response('boom', 500),
      );
      await expectLater(
        () => performVertexAiEvalRest(
          project: 'p1',
          location: 'us-central1',
          dataset: const <Map<String, String?>>[
            <String, String?>{'prompt': 'a', 'response': 'b'},
          ],
          metrics: const <String>['coherence'],
          httpClient: failClient,
        ),
        throwsStateError,
      );
    });

    test('GEPARootAgentOptimizerConfig.fromJson parses model_configuration map', () {
      final GEPARootAgentOptimizerConfig cfg =
          GEPARootAgentOptimizerConfig.fromJson(<String, Object?>{
            'max_metric_calls': 15,
            'model_configuration': <String, Object?>{
              'temperature': 0.25,
              'top_p': 0.8,
              'max_output_tokens': 512,
            },
          });
      expect(cfg.maxMetricCalls, 15);
      expect(cfg.modelConfiguration.temperature, 0.25);
      expect(cfg.modelConfiguration.topP, 0.8);
      expect(cfg.modelConfiguration.maxOutputTokens, 512);
    });
  });
}
