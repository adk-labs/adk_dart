import 'package:adk_mcp/adk_mcp.dart';

/// Connects to a Streamable HTTP MCP server with [McpRemoteClient] and lists tools.
Future<void> main() async {
  final McpRemoteClient client = McpRemoteClient(
    clientInfoName: 'adk_mcp_example',
    clientInfoVersion: '1.0.0',
  );

  final StreamableHTTPConnectionParams connection =
      StreamableHTTPConnectionParams(url: 'http://localhost:8000/mcp');

  final List<Map<String, Object?>> tools = await client.listTools(
    connectionParams: connection,
  );
  print(tools);
}
