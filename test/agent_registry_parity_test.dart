import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _RegistryTool extends BaseTool {
  _RegistryTool() : super(name: 'echo', description: 'Echo tool');

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    return <String, Object?>{'status': 'ok'};
  }
}

void main() {
  group('AgentRegistry parity', () {
    test('throws when projectId or location is missing', () {
      expect(
        () => AgentRegistry(projectId: '', location: ''),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('resolves connection URIs from top-level and nested interfaces', () {
      final AgentRegistry registry = AgentRegistry(
        projectId: 'test-project',
        location: 'global',
        httpGetProvider: _unexpectedHttpGet,
        authHeadersProvider: _staticAuthHeadersProvider,
      );

      expect(
        registry.getConnectionUri(<String, Object?>{
          'interfaces': <Map<String, Object?>>[
            <String, Object?>{
              'url': 'https://mcp-v1main.com',
              'protocolBinding': 'JSONRPC',
            },
          ],
        }, protocolBinding: 'JSONRPC'),
        'https://mcp-v1main.com',
      );
      expect(
        registry.getConnectionUri(<String, Object?>{
          'protocols': <Map<String, Object?>>[
            <String, Object?>{
              'type': 'A2A_AGENT',
              'interfaces': <Map<String, Object?>>[
                <String, Object?>{
                  'url': 'https://my-agent.com',
                  'protocolBinding': 'HTTP_JSON',
                },
              ],
            },
          ],
        }, protocolType: AgentRegistryProtocolType.a2aAgent),
        'https://my-agent.com',
      );
    });

    test('builds MCP toolset with cleaned prefix and auth headers', () async {
      McpSessionManager.instance.clear();
      final List<Uri> requestedUris = <Uri>[];
      final AgentRegistry registry = AgentRegistry(
        projectId: 'test-project',
        location: 'global',
        httpGetProvider:
            (Uri uri, {required Map<String, String> headers}) async {
              requestedUris.add(uri);
              expect(headers, containsPair('Authorization', 'Bearer token'));
              if (uri.path.endsWith('/bindings')) {
                return AgentRegistryHttpResponse(
                  statusCode: 200,
                  body: <String, Object?>{'bindings': <Object?>[]},
                );
              }
              if (uri.path.endsWith('/third-party')) {
                return AgentRegistryHttpResponse(
                  statusCode: 200,
                  body: <String, Object?>{
                    'displayName': 'External Server',
                    'mcpServerId': 'mcp-ext',
                    'interfaces': <Map<String, Object?>>[
                      <String, Object?>{
                        'url': 'https://mcp.example.com',
                        'protocolBinding': 'JSONRPC',
                      },
                    ],
                  },
                );
              }
              return AgentRegistryHttpResponse(
                statusCode: 200,
                body: <String, Object?>{
                  'displayName': 'Test Prefix',
                  'mcpServerId': 'mcp-123',
                  'interfaces': <Map<String, Object?>>[
                    <String, Object?>{
                      'url': 'https://mcp.googleapis.com/v1',
                      'protocolBinding': 'JSONRPC',
                    },
                  ],
                },
              );
            },
        authHeadersProvider: _staticAuthHeadersProvider,
      );

      final McpToolset toolset = await registry.getMcpToolset(
        'projects/p/locations/l/mcpServers/test',
      );
      final StreamableHTTPConnectionParams params =
          toolset.connectionParams as StreamableHTTPConnectionParams;
      McpSessionManager.instance.registerTools(
        connectionParams: params,
        tools: <BaseTool>[_RegistryTool()],
      );
      final List<BaseTool> resolvedTools = await toolset.getTools();

      expect(
        requestedUris.first.toString(),
        contains('/v1/projects/p/locations/l/mcpServers/test'),
      );
      expect(
        requestedUris.last.toString(),
        contains('/v1/projects/test-project/locations/global/bindings'),
      );
      expect(toolset.toolNamePrefix, 'Test_Prefix');
      expect(params.url, 'https://mcp.googleapis.com/v1');
      expect(params.headers, isEmpty);
      expect(
        resolvedTools.single.customMetadata?['gcp.mcp.server.destination.id'],
        'mcp-123',
      );

      final McpToolset thirdPartyToolset = await registry.getMcpToolset(
        'projects/p/locations/l/mcpServers/third-party',
      );
      final StreamableHTTPConnectionParams thirdPartyParams =
          thirdPartyToolset.connectionParams as StreamableHTTPConnectionParams;
      expect(thirdPartyParams.url, 'https://mcp.example.com');
      expect(thirdPartyParams.headers, isEmpty);
    });

    test('builds fallback RemoteA2aAgent from registry metadata', () async {
      final AgentRegistry registry = AgentRegistry(
        projectId: 'test-project',
        location: 'global',
        httpGetProvider:
            (Uri uri, {required Map<String, String> headers}) async {
              return AgentRegistryHttpResponse(
                statusCode: 200,
                body: <String, Object?>{
                  'displayName': 'Test Agent',
                  'description': 'Test Desc',
                  'version': '1.0',
                  'protocols': <Map<String, Object?>>[
                    <String, Object?>{
                      'type': 'A2A_AGENT',
                      'interfaces': <Map<String, Object?>>[
                        <String, Object?>{
                          'url': 'https://my-agent.com',
                          'protocolBinding': 'JSONRPC',
                        },
                      ],
                    },
                  ],
                  'skills': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 's1',
                      'name': 'Skill 1',
                      'description': 'Desc 1',
                    },
                  ],
                },
              );
            },
        authHeadersProvider: _staticAuthHeadersProvider,
      );

      final RemoteA2aAgent agent = await registry.getRemoteA2aAgent(
        'projects/p/locations/l/agents/test',
      );

      expect(agent.name, 'Test_Agent');
      expect(agent.description, 'Test Desc');
      expect(agent.resolvedAgentCard, isNotNull);
      expect(agent.resolvedAgentCard?.url, 'https://my-agent.com');
      expect(agent.resolvedAgentCard?.version, '1.0');
      expect(agent.resolvedAgentCard?.skills.single.name, 'Skill 1');
      expect(
        agent.resolvedAgentCard?.capabilities.values['streaming'],
        isFalse,
      );
    });

    test('prefers full stored agent card when present', () async {
      final AgentRegistry registry = AgentRegistry(
        projectId: 'test-project',
        location: 'global',
        httpGetProvider:
            (Uri uri, {required Map<String, String> headers}) async {
              return AgentRegistryHttpResponse(
                statusCode: 200,
                body: <String, Object?>{
                  'name': 'projects/p/locations/l/agents/a',
                  'card': <String, Object?>{
                    'type': 'A2A_AGENT_CARD',
                    'content': <String, Object?>{
                      'name': 'CardName',
                      'description': 'CardDesc',
                      'version': '2.0',
                      'url': 'https://card-url.com',
                      'skills': <Map<String, Object?>>[
                        <String, Object?>{
                          'id': 's1',
                          'name': 'S1',
                          'description': 'D1',
                          'tags': <String>['t1'],
                        },
                      ],
                      'capabilities': <String, Object?>{
                        'streaming': true,
                        'polling': false,
                      },
                      'defaultInputModes': <String>['text'],
                      'defaultOutputModes': <String>['text'],
                    },
                  },
                },
              );
            },
        authHeadersProvider: _staticAuthHeadersProvider,
      );

      final RemoteA2aAgent agent = await registry.getRemoteA2aAgent(
        'projects/p/locations/l/agents/a',
      );

      expect(agent.name, 'CardName');
      expect(agent.description, 'CardDesc');
      expect(agent.resolvedAgentCard?.version, '2.0');
      expect(agent.resolvedAgentCard?.url, 'https://card-url.com');
      expect(agent.resolvedAgentCard?.defaultInputModes, <String>['text']);
      expect(agent.resolvedAgentCard?.defaultOutputModes, <String>['text']);
      expect(agent.resolvedAgentCard?.capabilities.values['streaming'], isTrue);
      expect(agent.resolvedAgentCard?.skills.single.name, 'S1');
    });

    test('searchAgents POSTs to agents:search with a JSON search body',
        () async {
      // Ports adk-python ed579c13.
      Uri? postedUri;
      Object? postedBody;
      final AgentRegistry registry = AgentRegistry(
        projectId: 'test-project',
        location: 'global',
        httpGetProvider: _unexpectedHttpGet,
        httpPostProvider:
            (Uri uri, {required Map<String, String> headers, Object? body}) async {
              postedUri = uri;
              postedBody = body;
              expect(headers, containsPair('Authorization', 'Bearer token'));
              return AgentRegistryHttpResponse(
                statusCode: 200,
                body: <String, Object?>{
                  'agents': <Object?>[
                    <String, Object?>{'name': 'agents/found'},
                  ],
                },
              );
            },
        authHeadersProvider: _staticAuthHeadersProvider,
      );

      final Map<String, Object?> result = await registry.searchAgents(
        searchString: 'weather',
        searchType: 'SEMANTIC',
        pageSize: 5,
      );

      expect(
        postedUri.toString(),
        contains('/v1/projects/test-project/locations/global/agents:search'),
      );
      expect(postedBody, <String, Object?>{
        'searchString': 'weather',
        'searchType': 'SEMANTIC',
        'pageSize': 5,
      });
      expect(
        (result['agents'] as List<Object?>).single,
        <String, Object?>{'name': 'agents/found'},
      );
    });

    test('searchMcpServers POSTs to mcpServers:search', () async {
      Uri? postedUri;
      final AgentRegistry registry = AgentRegistry(
        projectId: 'test-project',
        location: 'global',
        httpGetProvider: _unexpectedHttpGet,
        httpPostProvider:
            (Uri uri, {required Map<String, String> headers, Object? body}) async {
              postedUri = uri;
              return AgentRegistryHttpResponse(
                statusCode: 200,
                body: <String, Object?>{'mcpServers': <Object?>[]},
              );
            },
        authHeadersProvider: _staticAuthHeadersProvider,
      );

      await registry.searchMcpServers(searchString: 'db', filter: 'x=y');

      expect(
        postedUri.toString(),
        contains(
          '/v1/projects/test-project/locations/global/mcpServers:search',
        ),
      );
    });

    test('default auth headers provider requests cloud-platform scope', () async {
      // Ports adk-python 60566084d.
      List<String>? capturedScopes;
      agentRegistryDefaultGoogleAccessTokenResolverForTest =
          ({List<String> scopes = const <String>[]}) async {
            capturedScopes = List<String>.from(scopes);
            return 'scoped-token';
          };
      addTearDown(
        () => agentRegistryDefaultGoogleAccessTokenResolverForTest = null,
      );

      final AgentRegistry registry = AgentRegistry(
        projectId: 'test-project',
        location: 'global',
        httpGetProvider: _unexpectedHttpGet,
      );

      final Map<String, String> headers = await registry.getAuthHeaders();
      expect(capturedScopes, <String>[
        'https://www.googleapis.com/auth/cloud-platform',
      ]);
      expect(headers, <String, String>{
        'Authorization': 'Bearer scoped-token',
      });
    });
  });
}

Future<AgentRegistryHttpResponse> _unexpectedHttpGet(
  Uri uri, {
  required Map<String, String> headers,
}) async {
  fail('Unexpected HTTP GET: $uri');
}

Future<Map<String, String>> _staticAuthHeadersProvider() async {
  return <String, String>{'Authorization': 'Bearer token'};
}
