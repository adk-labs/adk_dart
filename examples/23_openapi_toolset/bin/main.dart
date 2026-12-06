/// Demonstrates [OpenAPIToolset] generating executable [RestApiTool]s from an OpenAPI spec.
library;

import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';

class _ScriptedOpenApiLlm extends BaseLlm {
  _ScriptedOpenApiLlm() : super(model: 'scripted-openapi-llm');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    FunctionResponse? toolResp;
    for (final Content content in request.contents) {
      for (final Part part in content.parts) {
        if (part.functionResponse != null) {
          toolResp = part.functionResponse;
        }
      }
    }
    if (toolResp == null) {
      yield LlmResponse(
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              name: 'get_pet_by_id',
              args: <String, dynamic>{'pet_id': '1'},
            ),
          ],
        ),
      );
      return;
    }

    yield LlmResponse(
      content: Content.modelText(
        'Pet lookup result from OpenAPI tool: ${jsonEncode(toolResp.response)}',
      ),
    );
  }
}

/// Runs the OpenAPI toolset example against a local demo server.
Future<void> main() async {
  final HttpServer server = await _startPetStoreServer();
  try {
    final String baseUrl = 'http://127.0.0.1:${server.port}';
    final Map<String, Object?> openApiSpec = <String, Object?>{
      'openapi': '3.0.3',
      'info': <String, Object?>{'title': 'PetStore Demo', 'version': '1.0.0'},
      'servers': <Map<String, Object?>>[
        <String, Object?>{'url': baseUrl},
      ],
      'paths': <String, Object?>{
        '/pets/{petId}': <String, Object?>{
          'get': <String, Object?>{
            'operationId': 'get_pet_by_id',
            'summary': 'Fetch pet details by ID.',
            'parameters': <Map<String, Object?>>[
              <String, Object?>{
                'name': 'petId',
                'in': 'path',
                'required': true,
                'schema': <String, Object?>{'type': 'string'},
              },
            ],
            'responses': <String, Object?>{
              '200': <String, Object?>{'description': 'Pet JSON'},
            },
          },
        },
      },
    };

    final OpenAPIToolset toolset = OpenAPIToolset(
      specDict: openApiSpec,
      allowPrivateNetworkAccess: true,
    );
    final List<BaseTool> tools = await toolset.getTools();
    print('Discovered OpenAPI tools: ${tools.map((t) => t.name).toList()}');

    final String? apiKey =
        Platform.environment['GEMINI_API_KEY'] ??
        Platform.environment['GOOGLE_API_KEY'];
    final Object model = (apiKey != null && apiKey.isNotEmpty)
        ? Gemini(
            model: 'gemini-4-hydrogen',
            environment: <String, String>{'GEMINI_API_KEY': apiKey},
          )
        : _ScriptedOpenApiLlm();

    final Agent agent = Agent(
      name: 'pet_store_agent',
      model: model,
      instruction: 'Use get_pet_by_id to answer pet questions.',
      tools: <Object>[toolset],
    );

    final InMemoryRunner runner = InMemoryRunner(agent: agent);
    final Session session = await runner.sessionService.createSession(
      appName: runner.appName,
      userId: 'user_1',
      sessionId: 'openapi_session',
    );

    await for (final Event event in runner.runAsync(
      userId: 'user_1',
      sessionId: session.id,
      newMessage: .userText('Get details for pet 1.'),
    )) {
      final String text =
          event.content?.parts.map((Part p) => p.text ?? '').join('') ?? '';
      if (text.isNotEmpty) {
        print('[${event.author}] $text');
      }
    }
  } finally {
    await server.close(force: true);
  }
}

Future<HttpServer> _startPetStoreServer() async {
  final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((HttpRequest req) async {
    if (req.uri.path == '/pets/1') {
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode(<String, Object?>{'id': '1', 'name': 'Biscuit', 'type': 'dog'}),
      );
    } else {
      req.response.statusCode = HttpStatus.notFound;
      req.response.write(jsonEncode(<String, Object?>{'error': 'Not found'}));
    }
    await req.response.close();
  });
  return server;
}
