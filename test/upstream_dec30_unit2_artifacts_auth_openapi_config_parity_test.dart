import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('FileArtifactService file_data URI references (2cdd88730)', () {
    late Directory tempDir;
    late FileArtifactService service;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('adk_file_uri_ref_');
      service = FileArtifactService(tempDir.path);
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('saves and loads external file_data URI', () async {
      final int version = await service.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc.pdf',
        artifact: Part.fromFileData(
          fileUri: 'https://example.com/files/doc.pdf',
          mimeType: 'application/pdf',
          displayName: 'Report',
        ),
      );
      expect(version, 0);

      final Part? loaded = await service.loadArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc.pdf',
      );
      expect(loaded?.fileData?.fileUri, 'https://example.com/files/doc.pdf');
      expect(loaded?.fileData?.mimeType, 'application/pdf');
      expect(loaded?.fileData?.displayName, 'Report');
    });

    test('saves and resolves artifact:// references across session and user scope', () async {
      await service.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'base.txt',
        artifact: Part.text('hello from target'),
      );
      await service.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'alias.txt',
        artifact: Part.fromFileData(
          fileUri:
              'artifact://apps/app/users/u1/sessions/s1/artifacts/base.txt/versions/0',
        ),
      );

      final Part? resolved = await service.loadArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'alias.txt',
      );
      expect(resolved?.text, 'hello from target');

      // Cross-scope save is rejected without creating a phantom key.
      await expectLater(
        service.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'bad.txt',
          artifact: Part.fromFileData(
            fileUri:
                'artifact://apps/app/users/other/sessions/s1/artifacts/secret.txt',
          ),
        ),
        throwsA(isA<InputValidationError>()),
      );
      expect(
        await service.listArtifactKeys(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
        ),
        isNot(contains('bad.txt')),
      );
    });

    test('rejects empty file_uri and enforces max reference depth', () async {
      await expectLater(
        service.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'empty.txt',
          artifact: Part.fromFileData(fileUri: '   '),
        ),
        throwsA(isA<InputValidationError>()),
      );
      expect(
        await service.listArtifactKeys(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
        ),
        isEmpty,
      );

      await service.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'leaf.txt',
        artifact: Part.text('leaf'),
      );
      String prev = 'leaf.txt';
      for (int i = 1; i <= maxArtifactReferenceDepth; i++) {
        final String name = 'hop$i.txt';
        await service.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: name,
          artifact: Part.fromFileData(
            fileUri:
                'artifact://apps/app/users/u1/sessions/s1/artifacts/$prev/versions/0',
          ),
        );
        prev = name;
      }
      expect(
        (await service.loadArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'hop$maxArtifactReferenceDepth.txt',
        ))?.text,
        'leaf',
      );

      await service.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'too_deep.txt',
        artifact: Part.fromFileData(
          fileUri:
              'artifact://apps/app/users/u1/sessions/s1/artifacts/$prev/versions/0',
        ),
      );
      await expectLater(
        service.loadArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'too_deep.txt',
        ),
        throwsA(isA<InputValidationError>()),
      );
    });
  });

  group('GcsArtifactService versioned key listing (5c4dcadd2)', () {
    test('lists only valid unpadded versioned objects and ignores stray blobs', () async {
      final GcsArtifactService service = GcsArtifactService(
        'my-bucket',
        authHeadersProvider: () async => const <String, String>{
          'authorization': 'Bearer tok',
        },
        httpRequestProvider: (GcsArtifactHttpRequest req) async {
          final String prefix = req.uri.queryParameters['prefix'] ?? '';
          final List<Map<String, String>> items = prefix.contains('/user/')
              ? <Map<String, String>>[
                  <String, String>{'name': 'app/u1/user/user:prefs.json/0'},
                  <String, String>{'name': 'app/u1/user/stray.txt'},
                  <String, String>{'name': 'app/u1/user/user:padded.json/01'},
                ]
              : prefix == 'app/u1/s1/padded.txt/'
              ? <Map<String, String>>[
                  <String, String>{'name': 'app/u1/s1/padded.txt/01'},
                  <String, String>{'name': 'app/u1/s1/padded.txt/2'},
                ]
              : <Map<String, String>>[
                  <String, String>{'name': 'app/u1/s1/report.txt/0'},
                  <String, String>{'name': 'app/u1/s1/nested/file.txt/12'},
                  <String, String>{'name': 'app/u1/s1/stray.txt'},
                  <String, String>{'name': 'app/u1/s1/dir/'},
                  <String, String>{'name': 'app/u1/s1/padded.txt/01'},
                  <String, String>{'name': 'app/u1/s1/latest.txt/latest'},
                  <String, String>{'name': 'app/u1/s1/0'},
                ];
          return GcsArtifactHttpResponse(
            statusCode: 200,
            bodyBytes: utf8.encode(jsonEncode(<String, Object?>{'items': items})),
          );
        },
      );

      final List<String> keys = await service.listArtifactKeys(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      expect(keys, <String>[
        'nested/file.txt',
        'report.txt',
        'user:prefs.json',
      ]);
      expect(
        await service.listVersions(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'padded.txt',
        ),
        <int>[2],
      );
    });
  });

  group('OAuth2DiscoveryManager trailing slash normalization (ff720bd13)', () {
    test('strips repeated trailing slashes for auth server and falls back for resource metadata', () async {
      final List<String> requested = <String>[];
      final OAuth2DiscoveryManager manager = OAuth2DiscoveryManager(
        httpGet: (Uri uri) async {
          requested.add(uri.toString());
          if (uri.toString() ==
              'https://auth.example.com/.well-known/oauth-authorization-server/tenant') {
            return (
              statusCode: 200,
              body: jsonEncode(<String, Object?>{
                'issuer': 'https://auth.example.com/tenant',
                'authorization_endpoint':
                    'https://auth.example.com/tenant/authorize',
                'token_endpoint': 'https://auth.example.com/tenant/token',
              }),
            );
          }
          if (uri.toString() ==
              'https://api.example.com/.well-known/oauth-protected-resource/mcp/') {
            return (statusCode: 404, body: 'not found');
          }
          if (uri.toString() ==
              'https://api.example.com/.well-known/oauth-protected-resource/mcp') {
            return (
              statusCode: 200,
              body: jsonEncode(<String, Object?>{
                'resource': 'https://api.example.com/mcp',
                'authorization_servers': <String>[
                  'https://auth.example.com/tenant',
                ],
              }),
            );
          }
          return (statusCode: 404, body: 'not found');
        },
      );

      final AuthorizationServerMetadata? authMeta = await manager
          .discoverAuthServerMetadata('https://auth.example.com/tenant///');
      expect(authMeta?.issuer, 'https://auth.example.com/tenant');

      final ProtectedResourceMetadata? resourceMeta = await manager
          .discoverResourceMetadata('https://api.example.com/mcp/');
      expect(resourceMeta?.resource, 'https://api.example.com/mcp');
      expect(
        requested,
        containsAll(<String>[
          'https://api.example.com/.well-known/oauth-protected-resource/mcp/',
          'https://api.example.com/.well-known/oauth-protected-resource/mcp',
        ]),
      );
    });
  });

  group('OpenApiSpecParser.sanitizeSchemaTypes position awareness (2fa33120b)', () {
    test('preserves instance values while still sanitizing nested schemas and header names', () {
      final OpenApiSpecParser parser = OpenApiSpecParser();
      final Map<String, Object?> sanitized = parser.sanitizeSchemaTypes(
        <String, Object?>{
          'openapi': '3.1.0',
          'x-custom': <String, Object?>{'type': 'NOT_A_TYPE'},
          'paths': <String, Object?>{
            '/items': <String, Object?>{
              'get': <String, Object?>{
                'responses': <String, Object?>{
                  '200': <String, Object?>{
                    'headers': <String, Object?>{
                      'x-next': <String, Object?>{
                        'schema': <String, Object?>{'type': 'STRING'},
                      },
                    },
                    'content': <String, Object?>{
                      'application/json': <String, Object?>{
                        'example': <String, Object?>{'type': 'custom'},
                        'schema': <String, Object?>{
                          'type': 'OBJECT',
                          'default': <String, Object?>{'type': 'keep-default'},
                          'enum': <Object?>[
                            <String, Object?>{'type': 'keep-enum'},
                          ],
                          'examples': <Object?>[
                            <String, Object?>{'type': 'keep-example'},
                          ],
                          'properties': <String, Object?>{
                            'count': <String, Object?>{'type': 'INTEGER'},
                          },
                          'anyOf': <Object?>[
                            <String, Object?>{'type': 'BOGUS'},
                            <String, Object?>{'type': 'STRING'},
                          ],
                        },
                      },
                    },
                  },
                },
              },
            },
          },
        },
      );

      expect(
        (sanitized['x-custom']! as Map<String, Object?>)['type'],
        'NOT_A_TYPE',
      );
      final Map<String, Object?> resp =
          ((((sanitized['paths']! as Map<String, Object?>)['/items']!
                      as Map<String, Object?>)['get']!
                  as Map<String, Object?>)['responses']!
              as Map<String, Object?>)['200']! as Map<String, Object?>;
      final Map<String, Object?> xNextSchema =
          ((resp['headers']! as Map<String, Object?>)['x-next']!
              as Map<String, Object?>)['schema']! as Map<String, Object?>;
      expect(xNextSchema['type'], 'string');

      final Map<String, Object?> jsonContent =
          (resp['content']! as Map<String, Object?>)['application/json']!
              as Map<String, Object?>;
      expect(
        (jsonContent['example']! as Map<String, Object?>)['type'],
        'custom',
      );

      final Map<String, Object?> schema =
          jsonContent['schema']! as Map<String, Object?>;
      expect(schema['type'], 'object');
      expect(
        (schema['default']! as Map<String, Object?>)['type'],
        'keep-default',
      );
      expect(
        ((schema['enum']! as List<Object?>).single as Map<String, Object?>)['type'],
        'keep-enum',
      );
      expect(
        ((schema['examples']! as List<Object?>).single as Map<String, Object?>)['type'],
        'keep-example',
      );
      expect(
        ((schema['properties']! as Map<String, Object?>)['count']!
            as Map<String, Object?>)['type'],
        'integer',
      );
      final List<Object?> anyOf = schema['anyOf']! as List<Object?>;
      expect((anyOf[0] as Map<String, Object?>).containsKey('type'), isFalse);
      expect((anyOf[1] as Map<String, Object?>)['type'], 'string');
    });
  });

  group('AgentConfig.json XHIGH thinking_level (aaca760cd)', () {
    test('defines ThinkingLevel with XHIGH and exposes thinking_level / thinkingLevel', () {
      final File schemaFile = File('lib/src/agents/config_schemas/AgentConfig.json');
      final Map<String, Object?> schema =
          jsonDecode(schemaFile.readAsStringSync()) as Map<String, Object?>;
      final Map<String, Object?> defs =
          schema[r'$defs']! as Map<String, Object?>;

      final Map<String, Object?> thinkingLevel =
          defs['ThinkingLevel']! as Map<String, Object?>;
      expect(
        thinkingLevel['enum'],
        containsAll(<String>[
          'THINKING_LEVEL_UNSPECIFIED',
          'MINIMAL',
          'LOW',
          'MEDIUM',
          'HIGH',
          'XHIGH',
        ]),
      );

      final Map<String, Object?> thinkingProps =
          (defs['ThinkingConfig']! as Map<String, Object?>)['properties']!
              as Map<String, Object?>;
      expect(
        thinkingProps.keys,
        containsAll(<String>[
          'includeThoughts',
          'include_thoughts',
          'thinkingBudget',
          'thinking_budget',
          'thinkingLevel',
          'thinking_level',
        ]),
      );

      final Map<String, Object?> genCfgProps =
          (defs['GenerateContentConfig']! as Map<String, Object?>)['properties']!
              as Map<String, Object?>;
      expect(genCfgProps.keys, containsAll(<String>['thinkingConfig', 'thinking_config']));
    });
  });
}
