import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

// Disposable 1024-bit RSA test key generated solely for unit-testing local
// RSASSA-PKCS1-v1_5 SHA-256 signing. Not a real credential.
const String _testOnlyRsaPrivateKeyPem = '''
-----BEGIN PRIVATE KEY-----
MIICdwIBADANBgkqhkiG9w0BAQEFAASCAmEwggJdAgEAAoGBANMgPVl0aZPBpfU/
Y2Cxx494+X2aTn+FyILOn4PK2TDQqJZUBagvr6wEHAjAcAW5IgmBoydw/VntB0XJ
eopKOmMg1dmjXkMsFFEGeER9quwKwj/aBaDpEegY8l2x2UV1MKLxTf4OHYsBfJuO
AcVIjoyeupyJLyuAtoxQrA/pX/hXAgMBAAECgYADReStllhsqfvgqXLo9NibKMz1
XYcKAxDwtjNS37ouP43dhr/vs42NpSKqIBGchRo5+4CEBARpeHs8Ybs8mZn+GDK8
BV8cwEKcKkv/eShs3MCQwUoQSPyC6e64gpm+5syA8EmC8C/Iv5u31IYq8voyHpa1
v8LMAKj/s2VOVkM3wQJBAPidXMZY+9ZQmYnuYuz6ZlnXE5wVrDnJk2cBxGfKGqEN
Kk/GisFUpStmOKXu5B9XF9ASZt1YMLeEopQH/AAwmNUCQQDZZclvYXfe/xL5eU8h
2VYGOmpDRjx7ria5l0pXmeAb2PRmdH73b/ghj3kEzHYJrx3uszYOeU6ThnvHeU97
8WJ7AkBUCJy7ToiRQF0lijZV86104IX4VDsKrV/tiWNh0aZ+mXybynhMMNhDeyHa
tIzXKxEZe57ZYl3VKjfp4WkEh2ihAkEAycYSVwFU+7EtUEUKcDVDBZbUJ8qZuoVh
xeGoi3PzMIWGGU3IximzWJrMTOrkJ4rUMkc9RePLTVuFqRdr8XKR3wJBAJzYGxSE
wQhNfnuxVT48gr1zb8T2yc/9iDDx+AJJ+ZxqDYd3S3A9Fc2c3fsrbzPKWQ2/xIDP
XY8feGq4WE36EUw=
-----END PRIVATE KEY-----
''';

List<int> _hexToBytes(String hex) {
  final List<int> out = <int>[];
  for (int i = 0; i < hex.length; i += 2) {
    out.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return out;
}

void main() {
  group('RestVertexAiRagClient', () {
    test(
      'uploadFile sends multipart/related request and retrievalQuery parses contexts',
      () async {
        String? capturedUploadPath;
        String? capturedUploadQuery;
        String? capturedUploadAuth;
        String? capturedUploadContentType;
        String? capturedUploadBody;
        String? capturedQueryPath;
        Map<String, Object?>? capturedQueryBody;

        final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          final String body = await utf8.decoder.bind(req).join();
          if (req.uri.path.endsWith(':upload')) {
            capturedUploadPath = req.uri.path;
            capturedUploadQuery = req.uri.query;
            capturedUploadAuth = req.headers.value(
              HttpHeaders.authorizationHeader,
            );
            capturedUploadContentType = req.headers.value(
              HttpHeaders.contentTypeHeader,
            );
            capturedUploadBody = body;
            req.response.statusCode = HttpStatus.ok;
            req.response.write('{"ragFile":{"name":"files/1"}}');
            await req.response.close();
            return;
          }

          if (req.uri.path.endsWith(':retrieveContexts')) {
            capturedQueryPath = req.uri.path;
            capturedQueryBody =
                (jsonDecode(body) as Map).cast<String, Object?>();
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode(<String, Object?>{
                'contexts': <String, Object?>{
                  'contexts': <Map<String, Object?>>[
                    <String, Object?>{
                      'sourceDisplayName': 'doc.txt',
                      'text': 'Matched RAG snippet',
                    },
                  ],
                },
              }),
            );
            await req.response.close();
            return;
          }

          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });

        final RestVertexAiRagClient client = RestVertexAiRagClient(
          project: 'p',
          location: 'us-central1',
          apiBaseUri: Uri.parse('http://127.0.0.1:${server.port}'),
          accessTokenProvider: () async => 'rag-token-123',
        );

        await client.uploadFile(
          corpusName: 'projects/p/locations/europe-west4/ragCorpora/c1',
          displayName: 'doc.txt',
          text: 'Hello RAG corpus!',
        );

        expect(
          capturedUploadPath,
          equals(
            '/upload/v1beta1/projects/p/locations/europe-west4/ragCorpora/c1/ragFiles:upload',
          ),
        );
        expect(capturedUploadQuery, equals('uploadType=multipart'));
        expect(capturedUploadAuth, equals('Bearer rag-token-123'));
        expect(
          capturedUploadContentType,
          startsWith('multipart/related; boundary='),
        );
        expect(
          capturedUploadBody,
          contains('{"rag_file":{"display_name":"doc.txt"}}'),
        );
        expect(capturedUploadBody, contains('Hello RAG corpus!'));

        final VertexAiRagRetrievalResponse res = await client.retrievalQuery(
          text: 'find snippet',
          ragCorpora: const <String>[
            'projects/p/locations/europe-west4/ragCorpora/c1',
          ],
          similarityTopK: 3,
        );
        expect(
          capturedQueryPath,
          equals('/v1beta1/projects/p/locations/us-central1:retrieveContexts'),
        );
        expect(capturedQueryBody?['query'], <String, Object?>{
          'text': 'find snippet',
          'similarity_top_k': 3,
        });
        expect(res.contexts, hasLength(1));
        expect(res.contexts.first.sourceDisplayName, equals('doc.txt'));
        expect(res.contexts.first.text, equals('Matched RAG snippet'));
      },
    );

    test('uploadFile throws HttpException on non-2xx status', () async {
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).drain<void>();
        req.response.statusCode = HttpStatus.forbidden;
        req.response.write('permission denied');
        await req.response.close();
      });

      final RestVertexAiRagClient client = RestVertexAiRagClient(
        project: 'p',
        apiBaseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        accessTokenProvider: () async => 'rag-token-123',
      );

      await expectLater(
        client.uploadFile(
          corpusName: 'projects/p/locations/us-central1/ragCorpora/c1',
          displayName: 'doc.txt',
          text: 'payload',
        ),
        throwsA(isA<http.ClientException>()),
      );
    });
  });

  group('GCS V4 Signed URL (pure Dart)', () {
    test(
      'GcsArtifactService.inMemory signs V4 URL locally with RSA-SHA256 from serviceAccountJson',
      () async {
        final String saJson = jsonEncode(<String, Object?>{
          'type': 'service_account',
          'client_email': 'signer@test-proj.iam.gserviceaccount.com',
          'private_key': _testOnlyRsaPrivateKeyPem,
        });
        final DateTime fixedNow = DateTime.utc(2026, 12, 3, 12, 0, 0);
        final GcsArtifactService service = GcsArtifactService.inMemory(
          'my-bucket',
          serviceAccountJson: saJson,
          clock: () => fixedNow,
        );
        await service.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'report.txt',
          artifact: Part.text('hello'),
        );

        final String? signedUrl = await service.getSignedUrl(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'report.txt',
          expiration: const Duration(hours: 1),
        );

        expect(signedUrl, isNotNull);
        final Uri uri = Uri.parse(signedUrl!);
        expect(uri.scheme, equals('https'));
        expect(uri.host, equals('storage.googleapis.com'));
        expect(uri.path, equals('/my-bucket/app/u1/s1/report.txt/0'));
        expect(
          uri.queryParameters['X-Goog-Algorithm'],
          equals('GOOG4-RSA-SHA256'),
        );
        expect(
          uri.queryParameters['X-Goog-Credential'],
          equals(
            'signer@test-proj.iam.gserviceaccount.com/20261203/auto/storage/goog4_request',
          ),
        );
        expect(uri.queryParameters['X-Goog-Date'], equals('20261203T120000Z'));
        expect(uri.queryParameters['X-Goog-Expires'], equals('3600'));
        expect(uri.queryParameters['X-Goog-SignedHeaders'], equals('host'));

        final String sigHex = uri.queryParameters['X-Goog-Signature']!;
        expect(sigHex, hasLength(256)); // 1024-bit RSA -> 128 bytes -> 256 hex

        // Reconstruct expected StringToSign and verify cryptographically.
        final int sigIdx = signedUrl.indexOf('&X-Goog-Signature=');
        final String rawQueryWithoutSig = signedUrl
            .substring(signedUrl.indexOf('?') + 1, sigIdx);
        final String canonicalRequest =
            'GET\n'
            '/my-bucket/app/u1/s1/report.txt/0\n'
            '$rawQueryWithoutSig\n'
            'host:storage.googleapis.com\n\n'
            'host\n'
            'UNSIGNED-PAYLOAD';
        final String hashedCanonical = sha256
            .convert(utf8.encode(canonicalRequest))
            .toString();
        final String stringToSign =
            'GOOG4-RSA-SHA256\n'
            '20261203T120000Z\n'
            '20261203/auto/storage/goog4_request\n'
            '$hashedCanonical';

        final RsaPrivateKey key = RsaPrivateKey.fromPem(
          _testOnlyRsaPrivateKeyPem,
        );
        expect(
          key.verifySha256(utf8.encode(stringToSign), _hexToBytes(sigHex)),
          isTrue,
        );
      },
    );

    test(
      'GcsArtifactService falls back to IAM signBlob REST when serviceAccountEmail is set',
      () async {
        final DateTime fixedNow = DateTime.utc(2026, 12, 3, 12, 0, 0);
        Uri? capturedSignBlobUri;
        String? capturedPayloadBase64;
        final List<int> fakeSignature = List<int>.generate(
          32,
          (int i) => i + 1,
        );

        final GcsArtifactService service = GcsArtifactService(
          'my-bucket',
          mode: GcsArtifactMode.live,
          serviceAccountEmail: 'signer@proj.iam.gserviceaccount.com',
          clock: () => fixedNow,
          authHeadersProvider: () async => <String, String>{
            HttpHeaders.authorizationHeader: 'Bearer iam-token',
          },
          httpRequestProvider: (GcsArtifactHttpRequest req) async {
            if (req.method == 'GET') {
              return GcsArtifactHttpResponse(
                statusCode: 200,
                bodyBytes: utf8.encode(
                  jsonEncode(<String, Object?>{
                    'name': 'app/u1/s1/file.bin/0',
                    'metadata': <String, Object?>{},
                  }),
                ),
              );
            }
            capturedSignBlobUri = req.uri;
            final Map<String, Object?> decoded =
                (jsonDecode(utf8.decode(req.bodyBytes)) as Map)
                    .cast<String, Object?>();
            capturedPayloadBase64 = decoded['payload'] as String?;
            return GcsArtifactHttpResponse(
              statusCode: 200,
              bodyBytes: utf8.encode(
                jsonEncode(<String, Object?>{
                  'signedBlob': base64Encode(fakeSignature),
                }),
              ),
            );
          },
        );

        final String? signedUrl = await service.getSignedUrl(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'file.bin',
          version: 0,
        );

        expect(
          capturedSignBlobUri.toString(),
          equals(
            'https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/'
            'signer%40proj.iam.gserviceaccount.com:signBlob',
          ),
        );
        expect(
          utf8.decode(base64Decode(capturedPayloadBase64!)),
          startsWith('GOOG4-RSA-SHA256\n20261203T120000Z\n'),
        );
        final Uri uri = Uri.parse(signedUrl!);
        expect(
          uri.queryParameters['X-Goog-Signature'],
          equals(
            '0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20',
          ),
        );
      },
    );
  });

  group('GoogleMapsConfig Secret Manager REST (pure Dart)', () {
    test(
      'resolves global and regional Secret Manager secrets and supports SA impersonation',
      () async {
        final List<String> requestedUrls = <String>[];
        final List<String?> authHeaders = <String?>[];

        final MockClient mockClient = MockClient((http.Request req) async {
          requestedUrls.add(req.url.toString());
          authHeaders.add(req.headers['authorization'] ?? req.headers['Authorization']);
          if (req.url.host == 'iamcredentials.googleapis.com') {
            return http.Response(
              jsonEncode(<String, Object?>{'accessToken': 'impersonated-tok'}),
              200,
            );
          }
          return http.Response(
            jsonEncode(<String, Object?>{
              'payload': <String, Object?>{
                'data': base64Encode(utf8.encode('AIza-secret-maps-key')),
              },
            }),
            200,
          );
        });

        // Global secret without impersonation
        final GoogleMapsConfig globalCfg = GoogleMapsConfig(
          secretResourceName: 'projects/p/secrets/maps/versions/latest',
          environment: const <String, String>{
            'GOOGLE_ACCESS_TOKEN': 'src-token',
          },
          httpClient: mockClient,
        );
        expect(await globalCfg.getApiKeyAsync(), equals('AIza-secret-maps-key'));
        expect(
          requestedUrls.last,
          equals(
            'https://secretmanager.googleapis.com/v1/projects/p/secrets/maps/versions/latest:access',
          ),
        );
        expect(authHeaders.last, equals('Bearer src-token'));

        // Regional secret with Service Account impersonation
        final GoogleMapsConfig regionalCfg = GoogleMapsConfig(
          secretResourceName:
              'projects/p/locations/us-central1/secrets/maps/versions/latest',
          serviceAccountEmail: 'maps-sa@p.iam.gserviceaccount.com',
          environment: const <String, String>{
            'GOOGLE_ACCESS_TOKEN': 'src-token',
          },
          httpClient: mockClient,
        );
        expect(
          await regionalCfg.getApiKeyAsync(),
          equals('AIza-secret-maps-key'),
        );
        expect(
          requestedUrls[requestedUrls.length - 2],
          equals(
            'https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/'
            'maps-sa%40p.iam.gserviceaccount.com:generateAccessToken',
          ),
        );
        expect(
          requestedUrls.last,
          equals(
            'https://secretmanager.us-central1.rep.googleapis.com/v1/'
            'projects/p/locations/us-central1/secrets/maps/versions/latest:access',
          ),
        );
        expect(authHeaders.last, equals('Bearer impersonated-tok'));
      },
    );
  });
}
