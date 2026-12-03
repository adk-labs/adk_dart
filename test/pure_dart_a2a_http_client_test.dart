import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

InvocationContext _buildContext(String text) {
  final Session session = Session(
    id: 's_a2a',
    appName: 'app',
    userId: 'u_1',
    events: <Event>[
      Event(
        author: 'user',
        invocationId: 'inv_a2a',
        content: Content.userText(text),
      ),
    ],
  );
  return InvocationContext(
    invocationId: 'inv_a2a',
    session: session,
    agent: LlmAgent(name: 'root_agent'),
    sessionService: InMemorySessionService(),
  );
}

void main() {
  group('HttpA2aClient & DefaultA2aClientFactory', () {
    test(
      'RemoteA2aAgent sends unary JSON-RPC message/send with A2A headers and converts A2aMessage',
      () async {
        String? capturedMethod;
        String? capturedVersionHeader;
        String? capturedCustomHeader;
        Map<String, Object?>? capturedRpc;

        final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          capturedMethod = req.method;
          capturedVersionHeader = req.headers.value(a2aVersionHeader);
          capturedCustomHeader = req.headers.value('x-custom-trace');
          final String body = await utf8.decoder.bind(req).join();
          capturedRpc = (jsonDecode(body) as Map).cast<String, Object?>();

          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': capturedRpc!['id'],
              'result': <String, Object?>{
                'kind': 'message',
                'messageId': 'resp-1',
                'role': 'agent',
                'contextId': 'ctx-99',
                'parts': <Map<String, Object?>>[
                  <String, Object?>{'kind': 'text', 'text': 'Hello from A2A!'},
                ],
              },
            }),
          );
          await req.response.close();
        });

        final String url = 'http://127.0.0.1:${server.port}';
        final AgentCard card = AgentCard(
          name: 'remote_echo',
          description: 'Echoes over A2A',
          url: url,
          version: '1.0.0',
          capabilities: AgentCapabilities(streaming: false),
        );

        final RemoteA2aAgent agent = RemoteA2aAgent(
          name: 'remote_echo',
          agentCard: card,
          config: A2aRemoteAgentConfig(
            requestInterceptors: <A2aRequestInterceptor>[
              A2aRequestInterceptor(
                beforeRequest: (ctx, request, params) {
                  params.clientCallContext ??= A2aClientCallContext();
                  params.clientCallContext!.state['http_kwargs'] =
                      <String, Object?>{
                        'headers': <String, String>{
                          'x-custom-trace': 'trace-123',
                        },
                      };
                  return A2aBeforeRequestResult.request(
                    request,
                    parameters: params,
                  );
                },
              ),
            ],
          ),
        );
        addTearDown(agent.cleanup);

        final List<Event> events = await agent
            .runAsync(_buildContext('ping'))
            .toList();

        expect(capturedMethod, equals('POST'));
        expect(capturedVersionHeader, equals(a2aProtocolVersion));
        expect(capturedCustomHeader, equals('trace-123'));
        expect(capturedRpc?['method'], equals('message/send'));
        final Map<String, Object?> params =
            (capturedRpc!['params'] as Map).cast<String, Object?>();
        final Map<String, Object?> wireMessage =
            (params['message'] as Map).cast<String, Object?>();
        expect(wireMessage['role'], equals('user'));
        expect((wireMessage['parts'] as List).first['text'], equals('ping'));

        expect(events, hasLength(1));
        expect(events.first.errorMessage, isNull);
        expect(events.first.content?.parts.first.text, equals('Hello from A2A!'));
        expect(events.first.customMetadata?['a2a:context_id'], equals('ctx-99'));
      },
    );

    test(
      'RemoteA2aAgent streams SSE task, status-update, and artifact-update via message/stream',
      () async {
        String? capturedRpcMethod;
        String? capturedAccept;

        final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          capturedAccept = req.headers.value(HttpHeaders.acceptHeader);
          final String body = await utf8.decoder.bind(req).join();
          final Map<String, Object?> rpc =
              (jsonDecode(body) as Map).cast<String, Object?>();
          capturedRpcMethod = rpc['method'] as String?;

          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType('text', 'event-stream');
          req.response.bufferOutput = false;

          void sendSse(Map<String, Object?> result) {
            req.response.write(
              'data: ${jsonEncode(<String, Object?>{'jsonrpc': '2.0', 'id': rpc['id'], 'result': result})}\n\n',
            );
          }

          sendSse(<String, Object?>{
            'kind': 'task',
            'id': 'task-1',
            'contextId': 'ctx-1',
            'status': <String, Object?>{'state': 'submitted'},
          });
          sendSse(<String, Object?>{
            'kind': 'status-update',
            'taskId': 'task-1',
            'contextId': 'ctx-1',
            'final': false,
            'status': <String, Object?>{
              'state': 'working',
              'message': <String, Object?>{
                'kind': 'message',
                'messageId': 'm-work',
                'role': 'agent',
                'parts': <Map<String, Object?>>[
                  <String, Object?>{'kind': 'text', 'text': 'Thinking...'},
                ],
              },
            },
          });
          sendSse(<String, Object?>{
            'kind': 'artifact-update',
            'taskId': 'task-1',
            'contextId': 'ctx-1',
            'lastChunk': true,
            'artifact': <String, Object?>{
              'artifactId': 'art-1',
              'parts': <Map<String, Object?>>[
                <String, Object?>{'kind': 'text', 'text': 'Final answer'},
              ],
            },
          });
          sendSse(<String, Object?>{
            'kind': 'status-update',
            'taskId': 'task-1',
            'contextId': 'ctx-1',
            'final': true,
            'status': <String, Object?>{'state': 'completed'},
          });
          await req.response.close();
        });

        final AgentCard card = AgentCard(
          name: 'remote_stream',
          description: 'Streams over A2A SSE',
          url: 'http://127.0.0.1:${server.port}',
          version: '1.0.0',
          capabilities: AgentCapabilities(streaming: true),
        );

        final RemoteA2aAgent agent = RemoteA2aAgent(
          name: 'remote_stream',
          agentCard: card,
        );
        addTearDown(agent.cleanup);

        final List<Event> events = await agent
            .runAsync(_buildContext('stream me'))
            .toList();

        expect(capturedRpcMethod, equals('message/stream'));
        expect(capturedAccept, contains('text/event-stream'));
        expect(events.any((Event e) => e.errorMessage != null), isFalse);
        expect(
          events.any(
            (Event e) =>
                e.content?.parts.any((Part p) => p.text == 'Final answer') ==
                true,
          ),
          isTrue,
        );
      },
    );

    test(
      'RemoteA2aAgent emits error event on HTTP 500 or JSON-RPC error',
      () async {
        final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => server.close(force: true));

        int requestCount = 0;
        server.listen((HttpRequest req) async {
          requestCount += 1;
          await utf8.decoder.bind(req).drain<void>();
          if (requestCount == 1) {
            req.response.statusCode = HttpStatus.internalServerError;
            req.response.write('backend down');
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': '1',
              'error': <String, Object?>{
                'code': -32000,
                'message': 'Upstream rejected request',
              },
            }),
          );
          await req.response.close();
        });

        final AgentCard card = AgentCard(
          name: 'remote_err',
          description: 'Error test',
          url: 'http://127.0.0.1:${server.port}',
          version: '1.0.0',
        );

        final RemoteA2aAgent agent1 = RemoteA2aAgent(
          name: 'remote_err',
          agentCard: card,
        );
        addTearDown(agent1.cleanup);
        final List<Event> httpErrEvents = await agent1
            .runAsync(_buildContext('hi'))
            .toList();
        expect(httpErrEvents, hasLength(1));
        expect(httpErrEvents.first.errorMessage, contains('500'));
        expect(
          httpErrEvents.first.customMetadata?['a2a:status_code'],
          equals('500'),
        );

        final RemoteA2aAgent agent2 = RemoteA2aAgent(
          name: 'remote_err',
          agentCard: card,
        );
        addTearDown(agent2.cleanup);
        final List<Event> rpcErrEvents = await agent2
            .runAsync(_buildContext('hi'))
            .toList();
        expect(rpcErrEvents, hasLength(1));
        expect(
          rpcErrEvents.first.errorMessage,
          contains('Upstream rejected request'),
        );
      },
    );
  });
}
