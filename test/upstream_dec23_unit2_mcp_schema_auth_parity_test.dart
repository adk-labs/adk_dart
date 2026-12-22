import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _SchemaTool extends BaseTool {
  _SchemaTool(this._declaration)
    : super(name: _declaration.name, description: _declaration.description);

  final FunctionDeclaration _declaration;

  @override
  FunctionDeclaration? getDeclaration() => _declaration;

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async => const <String, Object?>{};
}

void main() {
  group('62c207772: preserve nullable arguments in exported MCP JSON schemas', () {
    test('geminiToJsonSchema converts nullable types, enums, and refs without mutating input', () {
      final Map<String, dynamic> input = <String, dynamic>{
        'type': 'OBJECT',
        'properties': <String, dynamic>{
          'label': <String, dynamic>{'type': 'STRING', 'nullable': true},
          'count': <String, dynamic>{'type': 'INTEGER', 'nullable': true},
          'mode': <String, dynamic>{
            'type': 'STRING',
            'enum': <String>['fast', 'slow'],
            'nullable': true,
          },
          'refField': <String, dynamic>{
            r'$ref': r'#/$defs/Item',
            'nullable': true,
          },
        },
        r'$defs': <String, dynamic>{
          'Item': <String, dynamic>{'type': 'OBJECT'},
        },
      };

      final Map<String, Object?> output = geminiToJsonSchema(input);
      expect(output['type'], 'object');
      final Map<String, Object?> props =
          output['properties']! as Map<String, Object?>;

      final Map<String, Object?> label = props['label']! as Map<String, Object?>;
      expect(label['type'], <Object?>['string', 'null']);
      expect(label.containsKey('nullable'), isFalse);

      final Map<String, Object?> count = props['count']! as Map<String, Object?>;
      expect(count['type'], <Object?>['integer', 'null']);
      expect(count.containsKey('nullable'), isFalse);

      final Map<String, Object?> mode = props['mode']! as Map<String, Object?>;
      expect(mode['type'], <Object?>['string', 'null']);
      expect(mode['enum'], <Object?>['fast', 'slow', null]);
      expect(mode.containsKey('nullable'), isFalse);

      final Map<String, Object?> refField =
          props['refField']! as Map<String, Object?>;
      expect(refField.containsKey('nullable'), isFalse);
      expect(refField['anyOf'], <Object?>[
        <String, Object?>{r'$ref': r'#/$defs/Item'},
        <String, Object?>{'type': 'null'},
      ]);
      expect(output.containsKey(r'$defs'), isTrue);

      // Caller input map is untouched.
      expect(input['type'], 'OBJECT');
      expect((input['properties'] as Map)['label']['nullable'], isTrue);
    });

    test('adkToMcpToolType drops root nullable and keeps root as object', () {
      final _SchemaTool tool = _SchemaTool(
        FunctionDeclaration(
          name: 'search',
          description: 'Search',
          parameters: <String, dynamic>{
            'type': 'OBJECT',
            'nullable': true,
            'properties': <String, dynamic>{
              'q': <String, dynamic>{'type': 'STRING', 'nullable': true},
            },
          },
        ),
      );
      final Map<String, Object?> exported = adkToMcpToolType(tool);
      final Map<String, Object?> inputSchema =
          exported['inputSchema']! as Map<String, Object?>;
      expect(inputSchema['type'], 'object');
      expect(inputSchema.containsKey('nullable'), isFalse);
      final Map<String, Object?> q =
          (inputSchema['properties']! as Map<String, Object?>)['q']!
              as Map<String, Object?>;
      expect(q['type'], <Object?>['string', 'null']);
    });
  });

  group('03ff9b670: keep Basic auth header when username or password is empty', () {
    test('mergeMcpAuthAndProviderHeaders lets Basic header override provider Authorization case-insensitively', () {
      String basicFor(String user, String pass) =>
          'Basic ${base64Encode(utf8.encode('$user:$pass'))}';

      final Map<String, String> merged = mergeMcpAuthAndProviderHeaders(
        authHeaders: <String, String>{'Authorization': basicFor('', 'secret')},
        providerHeaders: const <String, String>{
          'authorization': 'Bearer provider-token',
          'x-extra': '1',
        },
      );
      expect(merged['Authorization'], basicFor('', 'secret'));
      expect(merged.containsKey('authorization'), isFalse);
      expect(merged['x-extra'], '1');
    });

    test('McpTool builds Basic auth for empty string username/password and omits when null', () async {
      final McpSessionManager manager = McpSessionManager.instance;
      manager.clear();
      final List<Map<String, String>?> seenHeaders = <Map<String, String>?>[];
      final SseServerParams params = SseServerParams(url: 'http://localhost:9999');
      manager.registerToolExecutor(
        connectionParams: params,
        toolName: 'ping',
        executor: (Map<String, dynamic> args, {Map<String, String>? headers}) async {
          seenHeaders.add(headers);
          return <String, Object?>{'ok': true};
        },
      );

      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u',
        sessionId: 's',
      );
      final McpBaseTool raw = McpBaseTool(name: 'ping', description: 'ping');

      Future<Map<String, String>?> runWithCred(HttpCredentials creds) async {
        final String credKey = 'basic_cred';
        session.state['temp:$credKey'] = AuthCredential(
          authType: AuthCredentialType.http,
          http: HttpAuth(scheme: 'basic', credentials: creds),
        );
        final InvocationContext inv = InvocationContext(
          invocationId: 'inv-1',
          agent: Agent(name: 'a', instruction: 'i'),
          session: session,
          sessionService: sessionService,
        );
        final McpTool tool = McpTool(
          mcpTool: raw,
          connectionParams: params,
          sessionManager: manager,
          authConfig: AuthConfig(authScheme: 'http', credentialKey: credKey),
          headerProvider: (_) => const <String, String>{
            'authorization': 'Bearer stale',
          },
        );
        await tool.run(
          args: const <String, dynamic>{},
          toolContext: ToolContext(inv),
        );
        return seenHeaders.last;
      }

      final Map<String, String>? emptyUser = await runWithCred(
        HttpCredentials(username: '', password: 'pw'),
      );
      expect(
        emptyUser?['Authorization'],
        'Basic ${base64Encode(utf8.encode(':pw'))}',
      );
      expect(emptyUser?.containsKey('authorization'), isFalse);

      final Map<String, String>? emptyPass = await runWithCred(
        HttpCredentials(username: 'u', password: ''),
      );
      expect(
        emptyPass?['Authorization'],
        'Basic ${base64Encode(utf8.encode('u:'))}',
      );

      final Map<String, String>? bothEmpty = await runWithCred(
        HttpCredentials(username: '', password: ''),
      );
      expect(
        bothEmpty?['Authorization'],
        'Basic ${base64Encode(utf8.encode(':'))}',
      );

      final Map<String, String>? nullUser = await runWithCred(
        HttpCredentials(username: null, password: 'pw'),
      );
      expect(nullUser?['authorization'], 'Bearer stale');
      expect(nullUser?.containsKey('Authorization'), isFalse);
    });
  });
}
