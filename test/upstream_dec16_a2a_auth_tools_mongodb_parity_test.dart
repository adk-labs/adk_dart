import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/a2a/converters/_user_parts.dart';
import 'package:test/test.dart';

class _CustomHintTool extends BaseTool {
  _CustomHintTool()
    : super(name: 'danger_op', description: 'Needs confirmation.');

  @override
  Future<bool> checkRequireConfirmation(
    Map<String, dynamic> args,
    ToolContext toolContext,
  ) async => true;

  @override
  String getConfirmationHint(
    Map<String, dynamic> args,
    ToolContext toolContext,
  ) => 'Custom hint for ${args['target']}';

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async => <String, Object?>{'ok': true};
}

class _SingleToolToolset extends BaseToolset {
  _SingleToolToolset(this._tool, {super.toolNamePrefix});

  final BaseTool _tool;

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    return <BaseTool>[_tool];
  }
}

class _VertexFallbackEmbedClient {
  final bool vertexai = true;
  final List<List<Content>> calls = <List<Content>>[];

  Future<Map<String, Object?>> embedContent({
    required String model,
    required List<Object?> contents,
    int? outputDimensionality,
    Map<String, Object?>? config,
  }) async {
    final List<Content> typed = contents.cast<Content>();
    calls.add(typed);
    if (typed.length > 1) {
      // Simulate Vertex returning a single combined vector for batch > 1.
      return <String, Object?>{
        'embeddings': <Map<String, Object?>>[
          <String, Object?>{
            'values': <double>[0.1, 0.2, 0.3],
          },
        ],
      };
    }
    return <String, Object?>{
      'embeddings': <Map<String, Object?>>[
        <String, Object?>{
          'values': <double>[0.4, 0.5, 0.6],
        },
      ],
    };
  }
}

void main() {
  group('Dec 16 A2A user parts and nested finish_task parity', () {
    test('toUserParts rejects function calls and strips model-only parts', () {
      expect(
        () => toUserParts(<Part>[
          Part.fromFunctionCall(name: 'tool', args: <String, dynamic>{}),
        ]),
        throwsA(isA<DisallowedUserPartError>()),
      );

      final List<Part> filtered = toUserParts(<Part>[
        Part.text('thought text', thought: true),
        Part.text(
          'hello',
          thoughtSignature: <int>[1, 2],
          partMetadata: <String, Object?>{
            'adk_thought_signature': 'sig',
            'keep': 'yes',
          },
        ),
        Part(executableCode: <String, Object?>{'code': 'print(1)'}),
      ]);

      expect(filtered, hasLength(2));
      expect(filtered[0].text, equals('hello'));
      expect(filtered[0].thoughtSignature, isNull);
      expect(filtered[0].partMetadata, equals(<String, Object?>{'keep': 'yes'}));
      expect(filtered[1].text, startsWith('Executed code:\n'));
    });

    test(
      'withoutNestedFinishTask strips nested finish_task parts only under isolationScope',
      () {
        final Event nestedOnlyFinish = Event(
          invocationId: 'inv-1',
          author: 'sub',
          branch: 'root.sub@call_1',
          isolationScope: 'call_1',
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(
                name: finishTaskToolName,
                args: <String, dynamic>{'result': 'done'},
              ),
            ],
          ),
        );
        expect(withoutNestedFinishTask(nestedOnlyFinish), isNull);

        final Event nestedWithDelta = Event(
          invocationId: 'inv-2',
          author: 'sub',
          branch: 'root.sub@call_1',
          isolationScope: 'call_1',
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: finishTaskToolName,
                response: <String, dynamic>{'result': finishTaskSuccessResult},
              ),
            ],
          ),
          actions: EventActions(
            skipSummarization: true,
            stateDelta: <String, Object?>{'k': 'v'},
          ),
        );
        final Event? stripped = withoutNestedFinishTask(nestedWithDelta);
        expect(stripped, isNotNull);
        expect(stripped!.content, isNull);
        expect(stripped.actions.stateDelta['k'], equals('v'));
        expect(stripped.actions.skipSummarization, isNull);

        final Event nonNested = Event(
          invocationId: 'inv-3',
          author: 'root',
          branch: 'root',
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(
                name: finishTaskToolName,
                args: <String, dynamic>{'result': 'done'},
              ),
            ],
          ),
        );
        expect(withoutNestedFinishTask(nonNested), same(nonNested));
      },
    );
  });

  group('Dec 16 Auth redaction parity', () {
    test('generateAuthRequest redacts serviceAccount and OAuth2 tokens', () {
      final AuthConfig config = AuthConfig(
        authScheme: 'oauth2_authorization_code',
        rawAuthCredential: AuthCredential(
          authType: AuthCredentialType.oauth2,
          apiKey: 'secret-key',
          serviceAccount: ServiceAccountAuth(
            serviceAccountCredential: ServiceAccountCredential(
              projectId: 'proj',
              privateKeyId: 'key-id',
              clientEmail: 'bot@example.com',
              privateKey: 'private-key',
              clientId: 'sa-client',
              authUri: 'https://accounts.google.com/o/oauth2/auth',
              tokenUri: 'https://oauth2.googleapis.com/token',
            ),
          ),
          oauth2: OAuth2Auth(
            clientId: 'cid',
            clientSecret: 'csecret',
            authCode: 'code-123',
            accessToken: 'access-123',
            refreshToken: 'refresh-123',
            idToken: 'id-123',
            authResponseUri: 'https://app.example.com/cb?code=123',
          ),
        ),
      );
      final AuthHandler handler = AuthHandler(authConfig: config);
      final AuthConfig redacted = handler.generateAuthRequest();
      expect(redacted.rawAuthCredential?.apiKey, isNull);
      expect(redacted.rawAuthCredential?.serviceAccount, isNull);
      expect(redacted.rawAuthCredential?.oauth2?.clientSecret, isNull);
      expect(redacted.rawAuthCredential?.oauth2?.authCode, isNull);
      expect(redacted.rawAuthCredential?.oauth2?.accessToken, isNull);
      expect(redacted.rawAuthCredential?.oauth2?.refreshToken, isNull);
      expect(redacted.rawAuthCredential?.oauth2?.idToken, isNull);
      expect(redacted.rawAuthCredential?.oauth2?.authResponseUri, isNull);
    });
  });

  group('Dec 16 OpenAPI server URL resolution parity', () {
    test(
      'resolves root, path, and operation servers and blocks HTTPS downgrade',
      () {
        final OpenApiSpecParser parser = OpenApiSpecParser();
        final List<ParsedOperation> ops = parser.parse(<String, Object?>{
          'openapi': '3.0.0',
          'servers': <Object?>[
            <String, Object?>{'url': 'https://root.example.com/v1'},
          ],
          'paths': <String, Object?>{
            '/items': <String, Object?>{
              'servers': <Object?>[
                <String, Object?>{'url': 'https://path.example.com/api'},
              ],
              'get': <String, Object?>{
                'operationId': 'list_items',
                'responses': <String, Object?>{'200': <String, Object?>{}},
              },
              'post': <String, Object?>{
                'operationId': 'create_item',
                'servers': <Object?>[
                  <String, Object?>{'url': '/v2'},
                ],
                'responses': <String, Object?>{'200': <String, Object?>{}},
              },
              'delete': <String, Object?>{
                'operationId': 'delete_item',
                'servers': <Object?>[
                  <String, Object?>{'url': 'http://insecure.example.com'},
                ],
                'responses': <String, Object?>{'200': <String, Object?>{}},
              },
            },
          },
        });

        final Map<String, String> byName = <String, String>{
          for (final ParsedOperation op in ops) op.name: op.endpoint.baseUrl,
        };
        expect(byName['list_items'], equals('https://path.example.com/api'));
        expect(byName['create_item'], equals('https://path.example.com/v2'));
        expect(byName['delete_item'], equals('https://path.example.com/api'));
      },
    );
  });

  group('Dec 16 BaseTool getConfirmationHint parity', () {
    test(
      'custom getConfirmationHint is forwarded by BaseToolset prefixing',
      () async {
        final _SingleToolToolset toolset = _SingleToolToolset(
          _CustomHintTool(),
          toolNamePrefix: 'ns',
        );
        final List<BaseTool> tools = await toolset.getToolsWithPrefix();
        expect(tools, hasLength(1));
        final BaseTool prefixed = tools.single;
        expect(prefixed.name, equals('ns_danger_op'));

        final InvocationContext inv = InvocationContext(
          invocationId: 'inv-hint',
          agent: LlmAgent(name: 'a', instruction: 'i'),
          session: Session(id: 's1', appName: 'app', userId: 'u1'),
          sessionService: InMemorySessionService(),
        );
        final ToolContext ctx = ToolContext(inv, functionCallId: 'fc-1');
        expect(
          prefixed.getConfirmationHint(<String, dynamic>{'target': 'db'}, ctx),
          equals('Custom hint for db'),
        );
      },
    );
  });

  group('Dec 16 MongoDB per-text Content embedding parity', () {
    test(
      'wraps each text as Content and falls back to individual calls on Vertex batch failure',
      () async {
        final _VertexFallbackEmbedClient client = _VertexFallbackEmbedClient();
        final MongoDbMemoryService service = MongoDbMemoryService(
          databaseName: 'test_db',
          connectionString: 'mongodb://localhost:27017',
          retrievalMode: 'vector',
          genaiClient: client,
          embeddingOutputDimensionality: 3,
        );

        await service.addSessionToMemory(
          Session(
            id: 's-mongo',
            appName: 'app',
            userId: 'u1',
            events: <Event>[
              Event(
                invocationId: 'i1',
                author: 'user',
                content: Content.userText('first memory'),
              ),
              Event(
                invocationId: 'i2',
                author: 'model',
                content: Content.modelText('second memory'),
              ),
            ],
          ),
        );

        expect(client.calls.first, hasLength(2));
        expect(
          client.calls.first.every((Content c) => c.parts.length == 1),
          isTrue,
        );
        // 1 failed batch call + 2 individual fallback calls = 3 calls
        expect(client.calls, hasLength(3));
      },
    );
  });
}
