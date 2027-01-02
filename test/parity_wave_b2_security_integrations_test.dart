import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/plugins/callback_helpers.dart' as cb;
import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class _NoopSlackApiClient implements SlackApiClient {
  @override
  Future<void> chatDelete({
    required String channel,
    required String ts,
  }) async {}

  @override
  Future<void> chatUpdate({
    required String channel,
    required String ts,
    required String text,
  }) async {}
}

String _b64UrlNoPad(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

List<int> _bigIntToBytes(BigInt value, int length) {
  final List<int> out = List<int>.filled(length, 0);
  BigInt current = value;
  for (int i = length - 1; i >= 0; i -= 1) {
    out[i] = (current & BigInt.from(0xff)).toInt();
    current >>= 8;
  }
  return out;
}

String _signTestRs256Jwt({
  required Map<String, Object?> claims,
  required String kid,
  required BigInt n,
  required BigInt d,
}) {
  final String header = _b64UrlNoPad(
    utf8.encode(jsonEncode(<String, Object?>{'alg': 'RS256', 'kid': kid})),
  );
  final String payload = _b64UrlNoPad(utf8.encode(jsonEncode(claims)));
  final String signingInput = '$header.$payload';
  const List<int> prefix = <int>[
    0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86,
    0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05,
    0x00, 0x04, 0x20,
  ];
  final List<int> hash = crypto.sha256.convert(utf8.encode(signingInput)).bytes;
  final int k = (n.bitLength + 7) ~/ 8;
  final int psLen = k - prefix.length - hash.length - 3;
  final List<int> em = <int>[
    0x00,
    0x01,
    ...List<int>.filled(psLen, 0xff),
    0x00,
    ...prefix,
    ...hash,
  ];
  BigInt m = BigInt.zero;
  for (final int b in em) {
    m = (m << 8) | BigInt.from(b);
  }
  final BigInt sig = m.modPow(d, n);
  return '$signingInput.${_b64UrlNoPad(_bigIntToBytes(sig, k))}';
}

void main() {
  group('Wave B2 security & integrations parity', () {
    test(
      'RestApiTool blocks DNS names resolving to private/metadata IPs',
      () async {
        restApiDnsLookupForTest = (String host) async => <InternetAddress>[
          InternetAddress('169.254.169.254'),
        ];
        addTearDown(() => restApiDnsLookupForTest = null);

        final RestApiTool tool = RestApiTool(
          name: 'fetch_secret',
          description: 'desc',
          endpoint: OperationEndpoint(
            baseUrl: 'https://evil.example',
            path: '/meta',
            method: 'GET',
          ),
          operation: <String, Object?>{'responses': <String, Object?>{}},
        );
        final Map<String, Object?> result = await tool.call(
          args: const <String, dynamic>{},
          toolContext: null,
        );
        expect('${result['error']}', contains('Blocked host: evil.example'));
      },
    );

    test(
      'TeamsHttpApp verifies RS256 JWKS signatures, checks issuer, rejects tampered tokens, and attaches outbound Bearer header',
      () async {
        // Small deterministic 512-bit RSA keypair generated solely for unit testing RS256 verification math.
        final BigInt pReal = BigInt.parse(
          '800000000000000000000000000000000000000000000000000000000012d695',
          radix: 16,
        );
        final BigInt qReal = BigInt.parse(
          '800000000000000000000000000000000000000000000000000000003ade6a21',
          radix: 16,
        );
        final BigInt n = pReal * qReal;
        final BigInt e = BigInt.from(65537);
        final BigInt phi = (pReal - BigInt.one) * (qReal - BigInt.one);
        final BigInt d = e.modInverse(phi);

        final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final String validJwt = _signTestRs256Jwt(
          kid: 'k1',
          n: n,
          d: d,
          claims: <String, Object?>{
            'aud': 'bot-app-id',
            'iss': 'https://api.botframework.com',
            'exp': now + 300,
          },
        );
        final String wrongIssJwt = _signTestRs256Jwt(
          kid: 'k1',
          n: n,
          d: d,
          claims: <String, Object?>{
            'aud': 'bot-app-id',
            'iss': 'https://attacker.example',
            'exp': now + 300,
          },
        );
        final int nLen = (n.bitLength + 7) ~/ 8;
        final Map<String, Object?> jwks = <String, Object?>{
          'keys': <Object?>[
            <String, Object?>{
              'kty': 'RSA',
              'kid': 'k1',
              'n': _b64UrlNoPad(_bigIntToBytes(n, nLen)),
              'e': _b64UrlNoPad(_bigIntToBytes(e, 3)),
            },
          ],
        };

        final TeamsHttpApp app = TeamsHttpApp(
          agentApp: SimpleTeamsAgentApplication(),
          authConfiguration: <String, Object?>{
            'clientId': 'bot-app-id',
            'allowedIssuers': <String>['https://api.botframework.com'],
            'jwks': jwks,
          },
          onMessage: (TeamsTurnContext _, [Object? _]) async {},
        );

        await app.validateBearerTokenAsync('Bearer $validJwt');
        final String tampered =
            '${validJwt.substring(0, validJwt.length - 2)}AA';
        await expectLater(
          () => app.validateBearerTokenAsync('Bearer $tampered'),
          throwsA(isA<HttpException>()),
        );
        await expectLater(
          () => app.validateBearerTokenAsync('Bearer $wrongIssJwt'),
          throwsA(isA<HttpException>()),
        );

        // Verify outbound Bearer header on reply server.
        String? seenAuth;
        final HttpServer replyServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => replyServer.close(force: true));
        replyServer.listen((HttpRequest req) async {
          seenAuth = req.headers.value(HttpHeaders.authorizationHeader);
          await utf8.decoder.bind(req).join();
          req.response.statusCode = 200;
          req.response.write('{}');
          await req.response.close();
        });

        final SimpleTeamsAgentApplication agentApp =
            SimpleTeamsAgentApplication();
        agentApp.registerActivityHandler('message', (
          TeamsTurnContext ctx, [
          Object? _,
        ]) async {
          await ctx.sendActivity('hi back');
        });
        final TeamsHttpApp outboundApp = TeamsHttpApp(
          agentApp: agentApp,
          authConfiguration: null,
          outboundTokenProvider: () async => 'outbound-tok-123',
          onMessage: (TeamsTurnContext _, [Object? _]) async {},
        );
        await outboundApp.handleMessagesPayload(<String, Object?>{
          'type': 'message',
          'text': 'hello',
          'conversation': <String, Object?>{'id': 'conv-1'},
          'serviceUrl': 'http://127.0.0.1:${replyServer.port}',
        });
        expect(seenAuth, 'Bearer outbound-tok-123');
      },
    );

    test(
      'HttpKmsClient round-trips via Cloud KMS REST and LocalKmsClient uses ephemeral secret per instance',
      () async {
        final List<String> paths = <String>[];
        final MockClient mock = MockClient((http.Request req) async {
          paths.add(req.url.path);
          final Map<Object?, Object?> body =
              jsonDecode(req.body) as Map<Object?, Object?>;
          if (req.url.path.endsWith(':encrypt')) {
            return http.Response(
              jsonEncode(<String, Object?>{'ciphertext': body['plaintext']}),
              200,
            );
          }
          return http.Response(
            jsonEncode(<String, Object?>{'plaintext': body['ciphertext']}),
            200,
          );
        });
        final HttpKmsClient kms = HttpKmsClient(
          httpClient: mock,
          accessTokenProvider: () async => 'tok',
        );
        const String key =
            'projects/p1/locations/global/keyRings/kr/cryptoKeys/ck';
        final KmsEncryptor encryptor = KmsEncryptor(
          kmsKeyName: key,
          asyncKmsClient: kms,
        );
        final EncryptedCredentialsResult enc = await encryptor.encryptAsync(
          token: 'secret-token',
        );
        final DecryptedCredentialsResult dec = await encryptor.decryptAsync(
          encryptedToken: enc.encryptedToken,
          wrappedDek: enc.wrappedDek,
        );
        expect(dec.token, 'secret-token');
        expect(paths, <String>['/v1/$key:encrypt', '/v1/$key:decrypt']);

        final LocalKmsClient a = LocalKmsClient();
        final LocalKmsClient b = LocalKmsClient();
        expect(a.masterSecret, isNot(equals(b.masterSecret)));
        expect(a.masterSecret, isNot('adk_local_kms_master_secret'));
        final Uint8List ct = a.encrypt(
          keyName: key,
          plaintext: Uint8List.fromList(utf8.encode('hello')),
        );
        expect(() => b.decrypt(keyName: key, ciphertext: ct), throwsArgumentError);
      },
    );

    test(
      'DefaultSlackSocketModeHandler dispatches events_api envelopes to SimpleSlackAppAdapter',
      () async {
        final SimpleSlackAppAdapter app = SimpleSlackAppAdapter(
          _NoopSlackApiClient(),
        );
        String? receivedText;
        app.onEvent('app_mention', (
          Map<String, Object?> event,
          SlackSay say,
        ) async {
          receivedText = event['text'] as String?;
          await say(text: 'pong', threadTs: event['ts'] as String?);
        });

        final DefaultSlackSocketModeHandler handler =
            DefaultSlackSocketModeHandler(
              slackApp: app,
              appToken: 'xapp-test',
            );
        await handler.handleEnvelope(<String, Object?>{
          'envelope_id': 'env-1',
          'type': 'events_api',
          'payload': <String, Object?>{
            'event': <String, Object?>{
              'type': 'app_mention',
              'channel': 'C123',
              'ts': '123.456',
              'text': 'ping',
            },
          },
        });
        expect(receivedText, 'ping');
      },
    );

    test('buildAuthHeaders converts oauth2, bearer, basic, and apiKey credentials', () {
      expect(
        buildAuthHeaders(
          AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(accessToken: 'oa-tok'),
          ),
        ),
        <String, String>{'Authorization': 'Bearer oa-tok'},
      );
      expect(
        buildAuthHeaders(
          AuthCredential(
            authType: AuthCredentialType.http,
            http: HttpAuth(
              scheme: 'basic',
              credentials: HttpCredentials(username: 'u', password: 'p'),
            ),
          ),
        ),
        <String, String>{
          'Authorization': 'Basic ${base64Encode(utf8.encode('u:p'))}',
        },
      );
      expect(
        buildAuthHeaders(
          AuthCredential(
            authType: AuthCredentialType.apiKey,
            apiKey: 'k-123',
          ),
          authScheme: SecurityScheme(
            type: AuthSchemeType.apiKey,
            name: 'X-Api-Key',
            inLocation: 'header',
          ),
        ),
        <String, String>{'X-Api-Key': 'k-123'},
      );
      expect(
        buildAuthHeaders(
          AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(),
          ),
        ),
        isNull,
      );
    });

    test('callback_helpers exposes isSensitiveUriSegment, holdsCredential, and maskCredentialValues', () {
      expect(isSensitiveUriSegment('token:usage'), isFalse);
      expect(isSensitiveUriSegment('user:api_key'), isTrue);
      final AuthCredential cred = AuthCredential(
        authType: AuthCredentialType.apiKey,
        apiKey: 'secret',
      );
      final Map<String, Object?> live = <String, Object?>{
        'safe': 'ok',
        'cred': cred,
      };
      final Map<String, Object?> dumped = <String, Object?>{
        'safe': 'ok',
        'cred': <String, Object?>{'apiKey': 'secret'},
      };
      expect(holdsCredential(live), isTrue);
      expect(holdsCredential(<String, Object?>{'safe': 'ok'}), isFalse);
      final (Object? masked, bool truncated) = cb.maskCredentialValues(
        live,
        dumped,
      );
      expect(truncated, isFalse);
      expect((masked! as Map)['safe'], 'ok');
      expect((masked as Map)['cred'], redactedSentinel);
    });
  });
}
