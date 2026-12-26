import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

ReadonlyContext _buildContext() {
  return ReadonlyContext(
    InvocationContext(
      invocationId: 'inv-1',
      agent: LlmAgent(name: 'a', model: 'm'),
      session: Session(id: 's1', appName: 'app', userId: 'u1'),
      sessionService: InMemorySessionService(),
    ),
  );
}

void main() {
  group('ApiRegistry dynamic async auth headers (adk-python d6d9008a7)', () {
    test('refreshes auth token lazily per request and overrides case-insensitively', () async {
      int tokenCounter = 0;
      final ApiRegistry registry = await ApiRegistry.create(
        apiRegistryProjectId: 'p1',
        headerProvider: (ReadonlyContext _) => <String, String>{
          'authorization': 'Bearer caller-override',
          'x-custom': 'yes',
        },
        authHeadersProvider: () async {
          tokenCounter += 1;
          return <String, String>{
            'Authorization': 'Bearer adc-$tokenCounter',
            'x-goog-user-project': 'quota-proj',
          };
        },
        httpGetProvider: (Uri uri, {required Map<String, String> headers}) async {
          return ApiRegistryHttpResponse(
            statusCode: 200,
            body: <String, Object?>{
              'mcpServers': <Map<String, Object?>>[
                <String, Object?>{
                  'name': 'google_srv',
                  'urls': <String>['https://mcp.googleapis.com/v1'],
                },
                <String, Object?>{
                  'name': 'other_srv',
                  'urls': <String>['https://example.com/mcp'],
                },
              ],
            },
          );
        },
      );

      final McpToolset googleToolset = registry.getToolset('google_srv');
      final StreamableHTTPConnectionParams params =
          googleToolset.connectionParams as StreamableHTTPConnectionParams;
      expect(params.headers, isEmpty);
      expect(tokenCounter, 1);

      final ReadonlyContext ctx = _buildContext();
      final Map<String, String> firstHeaders =
          await googleToolset.asyncHeaderProvider!(ctx);
      expect(tokenCounter, 2);
      expect(firstHeaders.containsKey('Authorization'), isFalse);
      expect(firstHeaders['authorization'], 'Bearer caller-override');
      expect(firstHeaders['x-goog-user-project'], 'quota-proj');
      expect(firstHeaders['x-custom'], 'yes');

      await googleToolset.asyncHeaderProvider!(ctx);
      expect(tokenCounter, 3);

      final McpToolset otherToolset = registry.getToolset('other_srv');
      expect(otherToolset.asyncHeaderProvider, isNotNull);
      final Map<String, String> otherHeaders =
          await otherToolset.asyncHeaderProvider!(ctx);
      expect(otherHeaders, <String, String>{
        'authorization': 'Bearer caller-override',
        'x-custom': 'yes',
      });
      expect(tokenCounter, 3);
    });

    test('supports async headerProvider for googleapis and non-google servers, and leaves null when unset', () async {
      int tokenCounter = 0;
      final ApiRegistry registry = await ApiRegistry.create(
        apiRegistryProjectId: 'p1',
        headerProvider: (ReadonlyContext _) async {
          await Future<void>.delayed(Duration.zero);
          return <String, String>{
            'AUTHORIZATION': 'Bearer async-caller',
            'x-async': '1',
          };
        },
        authHeadersProvider: () async {
          tokenCounter += 1;
          return <String, String>{
            'Authorization': 'Bearer adc-$tokenCounter',
            'x-goog-user-project': 'quota-proj',
          };
        },
        httpGetProvider: (Uri uri, {required Map<String, String> headers}) async {
          return ApiRegistryHttpResponse(
            statusCode: 200,
            body: <String, Object?>{
              'mcpServers': <Map<String, Object?>>[
                <String, Object?>{
                  'name': 'google_srv',
                  'urls': <String>['https://example.googleapis.com/mcp'],
                },
                <String, Object?>{
                  'name': 'other_srv',
                  'urls': <String>['https://mcp.example.com/mcp'],
                },
              ],
            },
          );
        },
      );

      final ReadonlyContext ctx = _buildContext();
      final int afterCreate = tokenCounter;

      final McpToolset googleToolset = registry.getToolset('google_srv');
      final Map<String, String> googleHeaders =
          await googleToolset.asyncHeaderProvider!(ctx);
      expect(tokenCounter, afterCreate + 1);
      expect(googleHeaders, <String, String>{
        'x-goog-user-project': 'quota-proj',
        'AUTHORIZATION': 'Bearer async-caller',
        'x-async': '1',
      });

      final McpToolset otherToolset = registry.getToolset('other_srv');
      final Map<String, String> otherHeaders =
          await otherToolset.asyncHeaderProvider!(ctx);
      expect(tokenCounter, afterCreate + 1);
      expect(otherHeaders, <String, String>{
        'AUTHORIZATION': 'Bearer async-caller',
        'x-async': '1',
      });

      final ApiRegistry registryNoProvider = ApiRegistry(
        apiRegistryProjectId: 'p1',
        mcpServers: <RegisteredMcpServer>[
          RegisteredMcpServer(
            name: 'other_srv',
            connectionParams: StreamableHTTPConnectionParams(
              url: 'https://mcp.example.com/mcp',
            ),
          ),
        ],
      );
      expect(
        registryNoProvider.getToolset('other_srv').asyncHeaderProvider,
        isNull,
      );
    });
  });

  group('McpToolset.getTools idempotent retry (adk-python 178714e7b)', () {
    test('retries once on TimeoutException and transient Exceptions, not Errors', () async {
      int timeoutAttempts = 0;
      final String recovered = await retryIdempotentMcpCall(() async {
        timeoutAttempts += 1;
        if (timeoutAttempts == 1) {
          throw TimeoutException('wait_for timeout');
        }
        return 'ok';
      });
      expect(recovered, 'ok');
      expect(timeoutAttempts, 2);

      int socketAttempts = 0;
      final String socketRecovered = await retryIdempotentMcpCall(() async {
        socketAttempts += 1;
        if (socketAttempts == 1) {
          throw const SocketException('transient reset');
        }
        return 'socket-ok';
      });
      expect(socketRecovered, 'socket-ok');
      expect(socketAttempts, 2);

      int httpAttempts = 0;
      final String httpRecovered = await retryIdempotentMcpCall(() async {
        httpAttempts += 1;
        if (httpAttempts == 1) {
          throw const HttpException('temporary 503');
        }
        return 'http-ok';
      });
      expect(httpRecovered, 'http-ok');
      expect(httpAttempts, 2);

      int doubleTimeoutAttempts = 0;
      await expectLater(
        () => retryIdempotentMcpCall(() async {
          doubleTimeoutAttempts += 1;
          throw TimeoutException('still timing out');
        }),
        throwsA(isA<TimeoutException>()),
      );
      expect(doubleTimeoutAttempts, 2);

      int stateErrorAttempts = 0;
      await expectLater(
        () => retryIdempotentMcpCall(() async {
          stateErrorAttempts += 1;
          throw StateError('boom');
        }),
        throwsA(isA<StateError>()),
      );
      expect(stateErrorAttempts, 1);

      int argErrorAttempts = 0;
      await expectLater(
        () => retryIdempotentMcpCall(() async {
          argErrorAttempts += 1;
          throw ArgumentError('bad arg');
        }),
        throwsA(isA<ArgumentError>()),
      );
      expect(argErrorAttempts, 1);

      int discarded = 0;
      int termAttempts = 0;
      final String afterTerm = await retryIdempotentMcpCall(
        () async {
          termAttempts += 1;
          if (termAttempts == 1) {
            throw McpHttpStatusException(
              statusCode: 404,
              body: 'session terminated',
              uri: Uri.parse('http://localhost/mcp'),
            );
          }
          return 'reconnected';
        },
        onSessionTerminated: () async {
          discarded += 1;
        },
      );
      expect(afterTerm, 'reconnected');
      expect(termAttempts, 2);
      expect(discarded, 1);
    });

    test('getTools retries once after session terminated HTTP 404', () async {
      int requestCount = 0;
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest request) async {
        if (request.method != 'POST') {
          request.response.statusCode = HttpStatus.methodNotAllowed;
          await request.response.close();
          return;
        }
        final String body = await utf8.decoder.bind(request).join();
        final Map<String, Object?> rpc =
            jsonDecode(body) as Map<String, Object?>;
        final String method = rpc['method'] as String;
        final Object? id = rpc['id'];

        request.response.headers.contentType = ContentType.json;
        if (method == 'initialize') {
          request.response.headers.set('MCP-Session-Id', 'sess-1');
          request.response.write(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': id,
              'result': <String, Object?>{
                'protocolVersion': '2025-11-25',
                'capabilities': <String, Object?>{
                  'tools': <String, Object?>{},
                },
                'serverInfo': <String, Object?>{
                  'name': 'retry-test',
                  'version': '1.0.0',
                },
              },
            }),
          );
          await request.response.close();
          return;
        }
        if (method == 'notifications/initialized') {
          request.response.statusCode = HttpStatus.accepted;
          await request.response.close();
          return;
        }
        if (method == 'tools/list') {
          requestCount += 1;
          if (requestCount == 1) {
            request.response.statusCode = HttpStatus.notFound;
            request.response.write('session terminated');
            await request.response.close();
            return;
          }
          request.response.write(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': id,
              'result': <String, Object?>{
                'tools': <Map<String, Object?>>[
                  <String, Object?>{
                    'name': 'echo',
                    'description': 'Echoes text',
                    'inputSchema': <String, Object?>{
                      'type': 'object',
                      'properties': <String, Object?>{},
                    },
                  },
                ],
              },
            }),
          );
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      final String url = 'http://${server.address.host}:${server.port}/mcp';
      final McpToolset toolset = McpToolset(
        connectionParams: StreamableHTTPConnectionParams(url: url),
      );
      final List<BaseTool> tools = await toolset.getTools();
      expect(requestCount, 2);
      expect(tools.map((BaseTool t) => t.name), <String>['echo']);
    });

    test('McpTool.run retries idempotent session initialize once but does not retry non-404 tools/call failure', () async {
      int initAttempts = 0;
      int toolCallAttempts = 0;
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest request) async {
        if (request.method != 'POST') {
          request.response.statusCode = HttpStatus.methodNotAllowed;
          await request.response.close();
          return;
        }
        final String body = await utf8.decoder.bind(request).join();
        final Map<String, Object?> rpc =
            jsonDecode(body) as Map<String, Object?>;
        final String method = rpc['method'] as String;
        final Object? id = rpc['id'];

        request.response.headers.contentType = ContentType.json;
        if (method == 'initialize') {
          initAttempts += 1;
          if (initAttempts == 1) {
            request.response.statusCode = HttpStatus.serviceUnavailable;
            request.response.write('transient init error');
            await request.response.close();
            return;
          }
          request.response.headers.set('MCP-Session-Id', 'sess-retry-init');
          request.response.write(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': id,
              'result': <String, Object?>{
                'protocolVersion': '2025-11-25',
                'capabilities': <String, Object?>{
                  'tools': <String, Object?>{},
                },
                'serverInfo': <String, Object?>{
                  'name': 'init-retry-test',
                  'version': '1.0.0',
                },
              },
            }),
          );
          await request.response.close();
          return;
        }
        if (method == 'notifications/initialized') {
          request.response.statusCode = HttpStatus.accepted;
          await request.response.close();
          return;
        }
        if (method == 'tools/call') {
          toolCallAttempts += 1;
          if (toolCallAttempts == 1) {
            request.response.write(
              jsonEncode(<String, Object?>{
                'jsonrpc': '2.0',
                'id': id,
                'result': <String, Object?>{
                  'content': <Map<String, Object?>>[
                    <String, Object?>{'type': 'text', 'text': 'first-ok'},
                  ],
                },
              }),
            );
            await request.response.close();
            return;
          }
          request.response.statusCode = HttpStatus.serviceUnavailable;
          request.response.write('non-404 call failure');
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      final String url = 'http://${server.address.host}:${server.port}/mcp';
      final McpTool tool = McpTool(
        mcpTool: McpBaseTool(name: 'ping', description: 'Pings server'),
        connectionParams: StreamableHTTPConnectionParams(url: url),
        sessionManager: McpSessionManager.instance,
      );
      final ToolContext toolContext = ToolContext(
        InvocationContext(
          invocationId: 'inv-mcp-retry',
          agent: LlmAgent(name: 'a', model: 'm'),
          session: Session(id: 's1', appName: 'app', userId: 'u1'),
          sessionService: InMemorySessionService(),
        ),
      );

      final Object? ok = await tool.run(
        args: const <String, dynamic>{},
        toolContext: toolContext,
      );
      expect(initAttempts, 2);
      expect(toolCallAttempts, 1);
      expect(ok, isA<Map<String, Object?>>());

      final Object? second = await tool.run(
        args: const <String, dynamic>{},
        toolContext: toolContext,
      );
      expect(toolCallAttempts, 2);
      expect(second, isA<Map<String, Object?>>());
      expect('${(second as Map<String, Object?>)['error']}', contains('503'));
    });
  });
}
