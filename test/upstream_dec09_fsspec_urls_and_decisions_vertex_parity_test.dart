import 'dart:async';
import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class _SigningMemoryFs extends InMemoryFsspecFilesystem {
  _SigningMemoryFs(this._protocol);

  final String _protocol;
  String? lastSignedKey;
  int? lastExpiration;
  Map<String, Object?>? lastOptions;

  @override
  Object? get protocol => _protocol;

  @override
  FutureOr<String> sign(
    String path, {
    required int expiration,
    Map<String, Object?> options = const <String, Object?>{},
  }) {
    lastSignedKey = path;
    lastExpiration = expiration;
    lastOptions = options;
    return 'https://signed.example.com/$path?exp=$expiration';
  }
}

void main() {
  setUp(() {
    overrideFeatureEnabled(FeatureName.fsspecArtifactService, true);
  });

  tearDown(() {
    overrideFeatureEnabled(FeatureName.fsspecArtifactService, false);
  });

  group('Commit Unit 5: Fsspec URLs & Vertex AI DecisionsClassifier (Dec 9)', () {
    test('FsspecArtifactService.getAuthenticatedUrl supports gs:// and follows artifact://', () async {
      final _SigningMemoryFs gcsFs = _SigningMemoryFs('gs');
      final FsspecArtifactService gcsService = FsspecArtifactService(
        'gs://my-bucket/root',
        fs: gcsFs,
      );
      await gcsService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc.txt',
        artifact: Part.text('hello'),
      );
      await gcsService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'alias.txt',
        artifact: Part.fromFileData(
          fileUri:
              'artifact://apps/app/users/u1/sessions/s1/artifacts/doc.txt/versions/0',
          mimeType: 'text/plain',
        ),
      );
      await gcsService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'ext.txt',
        artifact: Part.fromFileData(
          fileUri: 'https://example.com/file.txt',
          mimeType: 'text/plain',
        ),
      );

      final String? authUrl = await gcsService.getAuthenticatedUrl(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc.txt',
      );
      expect(
        authUrl,
        'https://storage.cloud.google.com/my-bucket/root/app/u1/s1/doc.txt/0',
      );

      final String? aliasUrl = await gcsService.getAuthenticatedUrl(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'alias.txt',
      );
      expect(aliasUrl, authUrl);

      expect(
        await gcsService.getAuthenticatedUrl(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'ext.txt',
        ),
        isNull,
      );
      expect(
        await gcsService.getAuthenticatedUrl(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'missing.txt',
        ),
        isNull,
      );

      final FsspecArtifactService s3Service = FsspecArtifactService(
        's3://my-bucket/root',
        fs: _SigningMemoryFs('s3'),
      );
      expect(
        () => s3Service.getAuthenticatedUrl(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'doc.txt',
        ),
        throwsUnsupportedError,
      );
    });

    test('FsspecArtifactService.getSignedUrl validates options & expiration', () async {
      final _SigningMemoryFs gcsFs = _SigningMemoryFs('gs');
      final FsspecArtifactService gcsService = FsspecArtifactService(
        'gs://my-bucket/root',
        fs: gcsFs,
        clock: () => 1000.0,
      );
      await gcsService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc.txt',
        artifact: Part.text('hello'),
      );

      final String? gcsSigned = await gcsService.getSignedUrl(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc.txt',
        expiration: 120,
        method: 'PUT',
        signingVersion: 'v4',
        options: const <String, Object?>{'responseType': 'text/plain'},
      );
      expect(gcsSigned, contains('exp=120'));
      expect(gcsFs.lastOptions?['method'], 'PUT');
      expect(gcsFs.lastOptions?['version'], 'v4');
      expect(gcsFs.lastOptions?['responseType'], 'text/plain');

      final _SigningMemoryFs s3Fs = _SigningMemoryFs('s3');
      final FsspecArtifactService s3Service = FsspecArtifactService(
        's3://my-bucket/root',
        fs: s3Fs,
        clock: () => 1000.0,
      );
      await s3Service.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc.txt',
        artifact: Part.text('hello'),
      );

      expect(
        () => s3Service.getSignedUrl(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'doc.txt',
          method: 'PUT',
        ),
        throwsArgumentError,
      );
      expect(
        () => s3Service.getSignedUrl(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'doc.txt',
          signingVersion: 'v4',
        ),
        throwsArgumentError,
      );
      expect(
        () => s3Service.getSignedUrl(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'doc.txt',
          expiration: 500, // in the past relative to clock 1000.0
        ),
        throwsArgumentError,
      );

      final String? s3Signed = await s3Service.getSignedUrl(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc.txt',
        expiration: const Duration(minutes: 10),
      );
      expect(s3Signed, contains('exp=600'));

      final FsspecArtifactService memService = FsspecArtifactService(
        'memory://bucket/root',
        fs: InMemoryFsspecFilesystem(),
      );
      expect(
        () => memService.getSignedUrl(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'doc.txt',
        ),
        throwsUnsupportedError,
      );
    });

    test('GeminiDecisionsClassifier calls Vertex AI endpoint and validates options', () async {
      late Uri capturedUrl;
      late Map<String, String> capturedHeaders;
      late Map<String, Object?> capturedBody;
      late bool capturedFollowRedirects;

      final MockClient mockHttp = MockClient((http.Request request) async {
        capturedUrl = request.url;
        capturedHeaders = request.headers;
        capturedFollowRedirects = request.followRedirects;
        capturedBody =
            jsonDecode(request.body) as Map<String, Object?>;
        return http.Response(
          jsonEncode(<String, Object?>{
            'answers': <String, Object?>{
              'safe': <String, Object?>{
                'type': 'noul',
                'noul': 0.9,
                'confidence': 0.9,
              },
            },
          }),
          200,
        );
      });

      final GeminiDecisionsClassifier classifier = GeminiDecisionsClassifier(
        vertexai: true,
        project: 'my-proj',
        location: 'us',
        credentials: const VertexDecisionsCredentials(
          token: 'oauth-tok',
          quotaProjectId: 'quota-proj',
        ),
        httpClient: mockHttp,
      );

      final ClassifierResponse res = await classifier.classify(
        input: 'hello',
        questions: <String, ClassifierQuestion>{
          'safe': Binary(instructions: 'Is this safe?'),
        },
      );
      expect(
        capturedUrl.toString(),
        'https://aiplatform.us.rep.googleapis.com/v1beta1/projects/my-proj/locations/us/decisions',
      );
      expect(capturedHeaders['authorization'], 'Bearer oauth-tok');
      expect(capturedHeaders['x-goog-user-project'], 'quota-proj');
      expect(capturedBody['model'], 'gemini-decision-exp');
      expect(capturedFollowRedirects, isFalse);
      expect((res.answers['safe'] as BinaryAnswer).probability, 0.9);

      // camelCase promptFeedback refusal
      final GeminiDecisionsClassifier blockedClassifier =
          GeminiDecisionsClassifier(
            vertexai: true,
            project: 'my-proj',
            credentials: const VertexDecisionsCredentials(token: 'oauth-tok'),
            httpClient: MockClient((http.Request req) async {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'promptFeedback': <String, Object?>{'blockReason': 'SAFETY'},
                }),
                200,
              );
            }),
          );
      final ClassifierResponse blockedRes = await blockedClassifier.classify(
        input: 'blocked',
        questions: <String, ClassifierQuestion>{
          'safe': Binary(instructions: 'Is this safe?'),
        },
      );
      expect(blockedRes.answers['safe'], isA<RefusalAnswer>());

      // Validation checks
      expect(
        () => GeminiDecisionsClassifier(vertexai: true, apiKey: 'k'),
        throwsArgumentError,
      );
      expect(
        () => GeminiDecisionsClassifier(vertexai: false, project: 'p'),
        throwsArgumentError,
      );
      expect(
        () => GeminiDecisionsClassifier(vertexai: true, project: '..'),
        throwsArgumentError,
      );
      expect(
        () => GeminiDecisionsClassifier(vertexai: true, location: 'us/east'),
        throwsArgumentError,
      );

      // Non-Google baseUrl without explicit credentials throws ArgumentError.
      final GeminiDecisionsClassifier nonGoogleAdc = GeminiDecisionsClassifier(
        vertexai: true,
        project: 'my-proj',
        baseUrl: 'https://proxy.example.com',
        httpClient: mockHttp,
      );
      await expectLater(
        nonGoogleAdc.classify(
          input: 'hi',
          questions: <String, ClassifierQuestion>{
            'q': Binary(instructions: 'Check'),
          },
        ),
        throwsArgumentError,
      );
    });
  });
}
