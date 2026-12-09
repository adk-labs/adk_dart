import 'dart:convert';

import 'package:adk_dart/adk_dart.dart' hide ServiceAccountCredentialExchanger;
import 'package:adk_dart/src/tools/openapi_tool/auth/credential_exchangers/service_account_exchanger.dart';
import 'package:archive/archive.dart';
import 'package:test/test.dart';

class _SimpleTool extends BaseTool {
  _SimpleTool(String name) : super(name: name, description: 'Simple tool');

  @override
  FunctionDeclaration? getDeclaration() =>
      FunctionDeclaration(name: name, description: description);

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async => <String, Object?>{'ok': true};
}

class _SimpleToolset extends BaseToolset {
  _SimpleToolset(this._tools, {super.toolNamePrefix});

  final List<BaseTool> _tools;

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async =>
      _tools;
}

Future<ToolContext> _newToolContext({
  String appName = 'app',
  String userId = 'u1',
  String sessionId = 's1',
}) async {
  final InMemorySessionService sessionService = InMemorySessionService();
  final Session session = await sessionService.createSession(
    appName: appName,
    userId: userId,
    sessionId: sessionId,
  );
  final LlmAgent agent = LlmAgent(name: 'root', model: 'gemini-2.5-flash');
  final InvocationContext inv = InvocationContext(
    sessionService: sessionService,
    invocationId: 'inv-$sessionId',
    agent: agent,
    session: session,
  );
  return ToolContext(inv);
}

List<int> _buildDocxBytes(String documentXml) {
  final Archive archive = Archive();
  final List<int> bytes = utf8.encode(documentXml);
  archive.addFile(ArchiveFile('word/document.xml', bytes.length, bytes));
  return ZipEncoder().encode(archive);
}

class _CountingMockStrategy extends BaseMockStrategy {
  @override
  Future<Map<String, Object?>> mock(
    BaseTool tool,
    Map<String, Object?> args,
    Object toolContext,
    ToolConnectionMap? toolConnectionMap,
    Map<String, Object?> stateStore, {
    String? environmentData,
  }) async {
    final int next = ((stateStore['count'] as int?) ?? 0) + 1;
    stateStore['count'] = next;
    return <String, Object?>{'count': next};
  }
}

void main() {
  group('Commit Unit 3: Tools, schemas, mTLS, DOCX & interrupts (Dec 9)', () {
    tearDown(() {
      resetServiceAccountTokenCacheForTesting();
      clearClientCertCacheForTesting();
    });

    test('RestApiTool rejects empty, whitespace, and null path params', () async {
      final List<String> requestedUrls = <String>[];
      final RestApiTool tool = RestApiTool(
        name: 'get_item',
        description: 'Get item',
        endpoint: OperationEndpoint(
          baseUrl: 'https://api.example.com',
          path: '/items/{item_id}',
          method: 'get',
        ),
        operation: <String, Object?>{
          'operationId': 'get_item',
          'parameters': <Map<String, Object?>>[
            <String, Object?>{
              'name': 'item_id',
              'in': 'path',
              'required': true,
              'schema': <String, Object?>{'type': 'string'},
            },
          ],
        },
        requestExecutor: ({required Map<String, Object?> requestParams}) async {
          requestedUrls.add('${requestParams['url']}');
          return RestApiResponse(statusCode: 200, text: '{"ok":true}');
        },
      );
      final ToolContext ctx = await _newToolContext();

      for (final Object? badValue in <Object?>[null, '', '   ', <String>[]]) {
        final Object res = await tool.call(
          args: <String, Object?>{'item_id': badValue},
          toolContext: ctx,
        );
        expect(res, isA<Map<String, Object?>>());
        expect('${(res as Map)['error']}', contains('item_id'));
      }
      expect(requestedUrls, isEmpty);

      final Object okZero = await tool.call(
        args: <String, Object?>{'item_id': 0},
        toolContext: ctx,
      );
      expect(okZero, <String, Object?>{'ok': true});
      expect(requestedUrls.single, 'https://api.example.com/items/0');
    });

    test('reservedToolNames and BaseToolset.getToolsWithPrefix skip collisions', () async {
      expect(reservedToolNames, containsAll(<String>[
        'adk_request_credential',
        'adk_request_confirmation',
        'adk_request_input',
        'transfer_to_agent',
        'set_model_response',
      ]));
      expect(mcpReservedToolNames, equals(reservedToolNames));

      final _SimpleToolset toolset = _SimpleToolset(
        <BaseTool>[_SimpleTool('to_agent'), _SimpleTool('safe')],
        toolNamePrefix: 'transfer',
      );
      final List<BaseTool> tools = await toolset.getToolsWithPrefix();
      expect(tools.map((BaseTool t) => t.name).toList(), <String>['transfer_safe']);
    });

    test('mTLS utils support sandbox and PSC hosts', () {
      expect(
        effectiveGoogleApisEndpoint(
          'https://pubsub.sandbox.googleapis.com/v1/topics',
          environment: const <String, String>{},
        ),
        'https://pubsub.mtls.sandbox.googleapis.com/v1/topics',
      );
      expect(
        isNonMtlsGoogleApisEndpoint(
          'https://pubsub.mtls.sandbox.googleapis.com/v1/topics',
        ),
        isFalse,
      );
      expect(
        isNonMtlsGoogleApisEndpoint(
          'https://myservice.p.googleapis.com/v1/items',
        ),
        isFalse,
      );
    });

    test('AgentSimulatorEngine isolates state stores per session', () async {
      final AgentSimulatorEngine engine = AgentSimulatorEngine(
        AgentSimulatorConfig(
          toolSimulationConfigs: <ToolSimulationConfig>[
            ToolSimulationConfig(
              toolName: 'counter_tool',
              mockStrategyType: MockStrategy.mockStrategyToolSpec,
            ),
          ],
        ),
        analyzer: ToolConnectionAnalyzer(
          llmName: 'gemini-2.5-flash',
          llm: Gemini(
            model: 'gemini-2.5-flash',
            environment: const <String, String>{'GEMINI_API_KEY': 'test-key'},
            generateHook: (LlmRequest req, bool stream) async* {
              yield LlmResponse(content: Content.modelText('{}'));
            },
          ),
        ),
        strategyFactory: (
          MockStrategy strategyType,
          String model,
          Object? modelConfig,
        ) {
          return _CountingMockStrategy();
        },
      );
      final _SimpleTool tool = _SimpleTool('counter_tool');
      final ToolContext ctx1 = await _newToolContext(sessionId: 's1');
      final ToolContext ctx2 = await _newToolContext(sessionId: 's2');

      final Map<String, Object?>? r1a = await engine.simulate(tool, <String, Object?>{}, ctx1);
      final Map<String, Object?>? r1b = await engine.simulate(tool, <String, Object?>{}, ctx1);
      final Map<String, Object?>? r2a = await engine.simulate(tool, <String, Object?>{}, ctx2);

      expect(r1a?['count'], 1);
      expect(r1b?['count'], 2);
      expect(r2a?['count'], 1);
    });

    test('dereferenceSchema enforces maxDepth, maxExpansions, and non-string refs', () {
      expect(
        () => dereferenceSchema(
          <String, dynamic>{
            r'$defs': <String, dynamic>{
              'A': <String, dynamic>{r'$ref': r'#/$defs/B'},
              'B': <String, dynamic>{'type': 'string'},
            },
            r'$ref': r'#/$defs/A',
          },
          maxDepth: 1,
        ),
        throwsArgumentError,
      );

      expect(
        () => dereferenceSchema(
          <String, dynamic>{
            r'$defs': <String, dynamic>{
              'Leaf': <String, dynamic>{'type': 'string'},
            },
            'type': 'object',
            'properties': <String, dynamic>{
              'a': <String, dynamic>{r'$ref': r'#/$defs/Leaf'},
              'b': <String, dynamic>{r'$ref': r'#/$defs/Leaf'},
            },
          },
          maxExpansions: 1,
        ),
        throwsArgumentError,
      );

      final Map<String, dynamic> nonStringRef = dereferenceSchema(
        <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            r'$ref': <String, dynamic>{'type': 'string'},
          },
        },
      );
      expect(
        (nonStringRef['properties'] as Map)[r'$ref'],
        <String, dynamic>{'type': 'string'},
      );
    });

    test('ServiceAccountCredentialExchanger caches and RestApiTool retries 401', () async {
      int mintCount = 0;
      final ServiceAccountCredentialExchanger exchanger =
          ServiceAccountCredentialExchanger(
            tokenResolver: (ServiceAccountAuth sa) async {
              mintCount += 1;
              return 'sa-token-$mintCount';
            },
          );
      final ServiceAccountAuth saConfig = ServiceAccountAuth(
        useDefaultCredential: true,
        scopes: <String>['https://www.googleapis.com/auth/cloud-platform'],
      );
      final AuthCredential saCred = AuthCredential(
        authType: AuthCredentialType.serviceAccount,
        serviceAccount: saConfig,
      );

      final List<String> seenAuthHeaders = <String>[];
      int callCount = 0;
      final RestApiTool tool = RestApiTool(
        name: 'call_sa',
        description: 'Call SA',
        endpoint: OperationEndpoint(
          baseUrl: 'https://example.googleapis.com',
          path: '/v1/ping',
          method: 'get',
        ),
        operation: <String, Object?>{'operationId': 'call_sa'},
        authScheme: <String, Object?>{'type': 'http', 'scheme': 'bearer'},
        authCredential: saCred,
        requestExecutor: ({required Map<String, Object?> requestParams}) async {
          callCount += 1;
          final Map<String, String> headers =
              (requestParams['headers'] as Map?)?.cast<String, String>() ??
              const <String, String>{};
          seenAuthHeaders.add(headers['Authorization'] ?? '');
          if (callCount == 1) {
            return RestApiResponse(
              statusCode: 401,
              text: 'unauthorized',
              headers: <String, List<String>>{
                'www-authenticate': <String>['Bearer realm="api"'],
              },
            );
          }
          return RestApiResponse(statusCode: 200, text: '{"status":"ok"}');
        },
      );
      tool.credentialExchanger.exchangers[AuthCredentialType.serviceAccount] =
          exchanger;

      final ToolContext ctx = await _newToolContext();
      final Object result = await tool.call(
        args: <String, Object?>{},
        toolContext: ctx,
      );
      expect(result, <String, Object?>{'status': 'ok'});
      expect(mintCount, 2);
      expect(seenAuthHeaders, <String>[
        'Bearer sa-token-1',
        'Bearer sa-token-2',
      ]);

      // Eviction helper removes cached token cleanly.
      expect(evictCachedServiceAccountToken(saConfig), isTrue);
      expect(evictCachedServiceAccountToken(saConfig), isFalse);
    });

    test('load_artifacts decodes XML references in DOCX artifacts', () async {
      final List<int> docxBytes = _buildDocxBytes(
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:body><w:p><w:r><w:t>Research &amp; Development &lt;2026&gt; &#x20AC; &#38; &#99999999; &#x0;</w:t></w:r></w:p></w:body>'
        '</w:document>',
      );
      final InMemoryArtifactService artifactService = InMemoryArtifactService();
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_docx',
      );
      await artifactService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_docx',
        filename: 'report.docx',
        artifact: Part.fromInlineData(
          mimeType:
              'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
          data: docxBytes,
        ),
      );
      final InvocationContext inv = InvocationContext(
        sessionService: sessionService,
        artifactService: artifactService,
        invocationId: 'inv-docx',
        agent: LlmAgent(name: 'root', model: 'gemini-2.5-flash'),
        session: session,
      );
      final ToolContext ctx = ToolContext(inv);
      final LoadArtifactsTool tool = LoadArtifactsTool();
      final Object? loaded = await tool.run(
        args: <String, dynamic>{'artifact_names': <String>['report.docx']},
        toolContext: ctx,
      );
      expect(loaded, isA<Map<String, dynamic>>());

      final LlmRequest req = LlmRequest(
        model: 'gemini-2.5-flash',
        contents: <Content>[
          Content.userText('read report.docx'),
          Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: 'load_artifacts',
                response: const <String, dynamic>{
                  'artifact_names': <String>['report.docx'],
                },
              ),
            ],
          ),
        ],
      );
      await tool.processLlmRequest(
        toolContext: ctx,
        llmRequest: req,
      );
      final String combined = req.contents
          .expand((Content c) => c.parts)
          .map((Part p) => p.text ?? '')
          .join('\n');
      expect(
        combined,
        contains('Research & Development <2026> \u20AC & &#99999999; &#x0;'),
      );
    });

    test('extractEventInterruptIds includes adk_request_confirmation fallback', () {
      final Event ev = Event(
        invocationId: 'inv1',
        author: 'agent',
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              name: requestConfirmationFunctionCallName,
              id: 'conf-123',
              args: <String, dynamic>{},
            ),
          ],
        ),
      );
      expect(extractEventInterruptIds(ev), <String>{'conf-123'});
    });
  });
}
