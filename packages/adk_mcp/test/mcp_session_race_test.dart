import 'dart:async';
import 'dart:convert';

import 'package:adk_mcp/adk_mcp.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  test('McpRemoteClient.ensureInitialized aborts when cleared mid-handshake', () async {
    final Completer<void> initStarted = Completer<void>();
    final Completer<void> releaseInit = Completer<void>();

    int requestCount = 0;
    final MockClient mockHttp = MockClient((http.Request req) async {
      requestCount += 1;
      if (!initStarted.isCompleted) {
        initStarted.complete();
      }
      await releaseInit.future;
      return http.Response(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': requestCount,
          'result': <String, Object?>{
            'protocolVersion': mcpLatestProtocolVersion,
            'capabilities': <String, Object?>{},
          },
        }),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    });

    final McpRemoteClient client = McpRemoteClient(
      clientInfoName: 'test-client',
      clientInfoVersion: '1.0.0',
      httpClientFactory: () => mockHttp,
    );
    final StreamableHTTPConnectionParams params = StreamableHTTPConnectionParams(
      url: 'https://example.com/mcp',
    );

    final Future<void> initFuture = client.ensureInitialized(params);
    await initStarted.future;
    client.clearConnection(params);
    releaseInit.complete();

    await expectLater(initFuture, throwsStateError);
    final int countAfterAbort = requestCount;
    await client.ensureInitialized(params);
    expect(requestCount, greaterThan(countAfterAbort));
  });
}
