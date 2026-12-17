import 'dart:async';
import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _CountingExchanger extends BaseCredentialExchanger {
  int exchangeCalls = 0;

  @override
  Future<ExchangeResult> exchange({
    required AuthCredential authCredential,
    String? authScheme,
  }) async {
    exchangeCalls += 1;
    await Future<void>.delayed(const Duration(milliseconds: 25));
    final AuthCredential exchanged = authCredential.copyWith();
    exchanged.oauth2?.accessToken = 'exchanged-token-$exchangeCalls';
    exchanged.oauth2?.authCode = null;
    exchanged.oauth2?.authResponseUri = null;
    return ExchangeResult(credential: exchanged, wasExchanged: true);
  }
}

enum _Priority {
  low(1),
  high(2);

  const _Priority(this.value);
  final int value;
}

void main() {
  group('Dec 17 async OAuth2 exchange lock parity', () {
    test(
      'serializes concurrent redemptions in the same session scope',
      () async {
        final _CountingExchanger exchanger = _CountingExchanger();
        final AuthConfig authConfig = AuthConfig(
          authScheme: 'oauth2_authorization_code',
          credentialKey: 'cred_oauth',
          rawAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(clientId: 'cid', clientSecret: 'csec'),
          ),
        );
        final State state = State(
          value: <String, Object?>{
            authTemporaryStateKey('cred_oauth'): AuthCredential(
              authType: AuthCredentialType.oauth2,
              oauth2: OAuth2Auth(clientId: 'cid', authCode: 'one-time-code'),
            ),
          },
          delta: <String, Object?>{},
        );

        final AuthHandler h1 = AuthHandler(
          authConfig: authConfig,
          oauth2Exchanger: exchanger,
        );
        final AuthHandler h2 = AuthHandler(
          authConfig: authConfig,
          oauth2Exchanger: exchanger,
        );

        final List<AuthCredential?> results =
            await Future.wait(<Future<AuthCredential?>>[
              h1.getAuthResponseAsync(
                state,
                lockScope: const <String>['app', 'u1', 's1'],
              ),
              h2.getAuthResponseAsync(
                state,
                lockScope: const <String>['app', 'u1', 's1'],
              ),
            ]);

        expect(exchanger.exchangeCalls, equals(1));
        expect(results[0]?.oauth2?.accessToken, equals('exchanged-token-1'));
        expect(results[1]?.oauth2?.accessToken, equals('exchanged-token-1'));
      },
    );
  });

  group('Dec 17 Google API custom method path params parity', () {
    test(
      'preserves path parameter schema, description, and default on custom methods',
      () async {
        final Map<String, Object?> spec = await GoogleApiToOpenApiConverter(
          'gmail',
          'v1',
          discoverySpec: <String, Object?>{
            'name': 'gmail',
            'version': 'v1',
            'baseUrl': 'https://gmail.googleapis.com/',
            'rootUrl': 'https://gmail.googleapis.com/',
            'servicePath': '',
            'resources': <String, Object?>{
              'users': <String, Object?>{
                'methods': <String, Object?>{
                  'runReport': <String, Object?>{
                    'id': 'gmail.users.runReport',
                    'path': 'gmail/v1/users/{userId}:runReport',
                    'httpMethod': 'POST',
                    'description': 'Run report.',
                    'parameters': <String, Object?>{
                      'userId': <String, Object?>{
                        'type': 'string',
                        'location': 'path',
                        'description': 'User email or me.',
                        'default': 'me',
                        'required': true,
                      },
                    },
                  },
                },
              },
            },
          },
        ).convert();

        final Map<String, Object?> paths =
            spec['paths']! as Map<String, Object?>;
        final Map<String, Object?> pathItem =
            paths['/gmail/v1/users/{userId}:runReport']!
                as Map<String, Object?>;
        final Map<String, Object?> post =
            pathItem['post']! as Map<String, Object?>;
        final List<Object?> params = post['parameters']! as List<Object?>;
        final Map<String, Object?> userParam =
            params.single as Map<String, Object?>;
        expect(userParam['name'], equals('userId'));
        expect(userParam['in'], equals('path'));
        expect(userParam['description'], equals('User email or me.'));
        expect(
          (userParam['schema'] as Map<String, Object?>)['default'],
          equals('me'),
        );
      },
    );
  });

  group('Dec 17 Spanner model-supplied embedding validation parity', () {
    test(
      'rejects invalid model-supplied embedding options before Spanner/embedder calls',
      () async {
        for (final Map<String, Object?> badOpts in <Map<String, Object?>>[
          <String, Object?>{'spanner_googlesql_embedding_model_name': ''},
          <String, Object?>{
            'spanner_postgresql_vertex_ai_embedding_model_endpoint':
                'projects/p/locations/us/publishers/other/models/m1',
          },
          <String, Object?>{
            'spanner_postgresql_vertex_ai_embedding_model_endpoint':
                'projects/p/locations/us/publishers/google/models/m1\n',
          },
          <String, Object?>{'vertex_ai_embedding_model_name': ''},
          <String, Object?>{
            'vertex_ai_embedding_model_name': 'projects/p/locations/l/models/m',
          },
          <String, Object?>{'vertex_ai_embedding_model_name': 123},
        ]) {
          final Map<String, Object?> res = await similaritySearch(
            projectId: 'p',
            instanceId: 'i',
            databaseId: 'd',
            tableName: 'tbl',
            query: 'q',
            embeddingColumnToSearch: 'emb',
            columns: const <String>['id'],
            embeddingOptions: badOpts,
            credentials: Object(),
          );
          expect(
            res['status'],
            equals('ERROR'),
            reason: 'Expected error for $badOpts',
          );
        }
      },
    );

    test(
      'vectorStoreSimilaritySearch bypasses similaritySearch model-only restrictions',
      () async {
        final Map<String, Object?> res = await vectorStoreSimilaritySearch(
          query: 'hello',
          credentials: Object(),
          settings: SpannerToolSettings(
            vectorStoreSettings: SpannerVectorStoreSettings(
              projectId: 'p',
              instanceId: 'i',
              databaseId: 'd',
              tableName: 't',
              contentColumn: 'c',
              embeddingColumn: 'e',
              vectorLength: 3,
              selectedColumns: const <String>['c'],
              vertexAiEmbeddingModelName:
                  'projects/p/locations/us-central1/publishers/google/models/text-embedding-005',
              additionalFilter: 'a = 1 OR b = 2',
            ),
          ),
        );
        // Fails at Spanner client lookup, NOT at model ID / filter validation.
        expect(
          '${res['error_details']}',
          isNot(contains('Invalid vertex_ai_embedding_model_name')),
        );
        expect('${res['error_details']}', isNot(contains('additional_filter')));
      },
    );
  });

  group('Dec 17 legacy non-string enum fallback parity', () {
    test(
      'parseParameterSchema and mapPydanticTypeToPropertySchema stringify enum values',
      () {
        final Map<String, dynamic> parsed = parseParameterSchema(
          name: 'priority',
          enumValues: _Priority.values,
          defaultValue: 2,
        );
        expect(parsed['priority']['type'], equals('string'));
        expect(parsed['priority']['enum'], equals(<String>['1', '2']));
        expect(parsed['priority']['default'], equals('2'));

        final Map<String, dynamic> legacy = <String, dynamic>{
          'type': 'integer',
          'enum': <Object?>[1, 2],
          'default': 1,
        };
        mapPydanticTypeToPropertySchema(legacy);
        expect(legacy['type'], equals('STRING'));
        expect(legacy['enum'], equals(<String>['1', '2']));
        expect(legacy['default'], equals('1'));
      },
    );
  });

  group(
    'Dec 17 BaseTool.fromConfig & ExecuteBashTool.fromConfig strict validation parity',
    () {
      test(
        'ExecuteBashTool.fromConfig resolves workspace relative to config and rejects bad fields',
        () {
          final ExecuteBashTool tool = ExecuteBashTool.fromConfig(
            ToolArgsConfig(
              values: <String, Object?>{
                'workspace': 'sandbox',
                'policy': <String, Object?>{
                  'allowed_command_prefixes': <String>['ls', 'pwd'],
                  'timeout_seconds': 10,
                },
              },
            ),
            '/tmp/agents/my_agent.yaml',
          );
          expect(tool.workspace.path, equals('/tmp/agents/sandbox'));
          expect(
            tool.policy.allowedCommandPrefixes,
            equals(<String>['ls', 'pwd']),
          );
          expect(tool.policy.timeoutSeconds, equals(10));

          expect(
            () => ExecuteBashTool.fromConfig(
              ToolArgsConfig(values: <String, Object?>{'unknown_key': 1}),
              '/tmp/agents/my_agent.yaml',
            ),
            throwsArgumentError,
          );
          expect(
            () => ExecuteBashTool.fromConfig(
              ToolArgsConfig(
                values: <String, Object?>{
                  'policy': <String, Object?>{
                    'allowed_command_prefixes': 'ls *',
                  },
                },
              ),
            ),
            throwsArgumentError,
          );
          expect(
            () => ExecuteBashTool.fromConfig(
              ToolArgsConfig(
                values: <String, Object?>{
                  'workspace': Uint8List.fromList(<int>[1, 2, 3]),
                },
              ),
            ),
            throwsArgumentError,
          );
        },
      );
    },
  );
}
