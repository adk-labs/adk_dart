import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _RecordingMemoryBankService extends VertexAiMemoryBankService {
  _RecordingMemoryBankService(this._profiles)
    : super(
        agentEngineId: 'engine-1',
        clientFactory: ({
          String? project,
          String? location,
          String? apiKey,
          Object? httpOptions,
        }) => InMemoryVertexAiMemoryBankApiClient(),
      );

  final List<VertexAiMemoryProfile> _profiles;
  final List<(String, String)> calls = <(String, String)>[];

  @override
  Future<List<VertexAiMemoryProfile>> retrieveProfiles({
    required String appName,
    required String userId,
  }) async {
    calls.add((appName, userId));
    return _profiles;
  }
}

ToolContext _buildToolContext({
  String appName = 'test-app',
  String userId = 'test-user',
}) {
  final InvocationContext invocationContext = InvocationContext(
    invocationId: 'inv-1',
    session: Session(id: 's-1', appName: appName, userId: userId),
    agent: LlmAgent(name: 'agent'),
    artifactService: InMemoryArtifactService(),
    sessionService: InMemorySessionService(),
  );
  return ToolContext(invocationContext, functionCallId: 'call-1');
}

void main() {
  tearDown(() {
    resetFeatureRegistryForTest();
  });

  test('loadProfiles returns non-empty profile payloads', () async {
    final _RecordingMemoryBankService memoryService =
        _RecordingMemoryBankService(<VertexAiMemoryProfile>[
          VertexAiMemoryProfile(
            schemaId: 'user-profile',
            profile: <String, Object?>{'name': 'Kim'},
          ),
          VertexAiMemoryProfile(
            schemaId: 'empty',
            profile: const <String, Object?>{},
          ),
          VertexAiMemoryProfile(schemaId: 'null-profile'),
        ]);
    final VertexAiLoadProfilesTool tool = VertexAiLoadProfilesTool(
      memoryService: memoryService,
    );

    final Map<String, Object?> result = await tool.loadProfiles(
      _buildToolContext(),
    );

    expect(result, <String, Object?>{
      'profiles': <Map<String, Object?>>[
        <String, Object?>{'name': 'Kim'},
      ],
    });
    expect(memoryService.calls, <(String, String)>[
      ('test-app', 'test-user'),
    ]);
  });

  test(
    'InMemoryVertexAiMemoryBankApiClient retrieves scope-keyed profiles via VertexAiMemoryBankService',
    () async {
      final InMemoryVertexAiMemoryBankApiClient apiClient =
          InMemoryVertexAiMemoryBankApiClient()..setProfiles(
            agentEngineId: 'engine-profiles-1',
            appName: 'test-app',
            userId: 'user-123',
            profiles: <VertexAiMemoryProfile>[
              VertexAiMemoryProfile(
                schemaId: 'prefs',
                profile: <String, Object?>{'theme': 'dark'},
              ),
            ],
          );
      final VertexAiMemoryBankService memoryService = VertexAiMemoryBankService(
        agentEngineId: 'engine-profiles-1',
        clientFactory: ({
          String? project,
          String? location,
          String? apiKey,
          Object? httpOptions,
        }) => apiClient,
      );
      final VertexAiLoadProfilesTool tool = VertexAiLoadProfilesTool(
        memoryService: memoryService,
      );

      final Map<String, Object?> result = await tool.run(
        args: const <String, dynamic>{},
        toolContext: _buildToolContext(appName: 'test-app', userId: 'user-123'),
      );

      expect(result, <String, Object?>{
        'profiles': <Map<String, Object?>>[
          <String, Object?>{'theme': 'dark'},
        ],
      });
    },
  );

  test('getDeclaration with jsonSchemaForFuncDecl disabled', () {
    overrideFeatureEnabled(FeatureName.jsonSchemaForFuncDecl, false);
    final VertexAiLoadProfilesTool tool = VertexAiLoadProfilesTool(
      memoryService: _RecordingMemoryBankService(const <VertexAiMemoryProfile>[]),
    );
    final FunctionDeclaration? declaration = tool.getDeclaration();

    expect(declaration, isNotNull);
    expect(declaration!.name, 'load_profiles');
    expect(declaration.parameters, <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    });
  });

  test('getDeclaration with jsonSchemaForFuncDecl enabled', () {
    overrideFeatureEnabled(FeatureName.jsonSchemaForFuncDecl, true);
    final VertexAiLoadProfilesTool tool = VertexAiLoadProfilesTool(
      memoryService: _RecordingMemoryBankService(const <VertexAiMemoryProfile>[]),
    );
    final FunctionDeclaration? declaration = tool.getDeclaration();

    expect(declaration, isNotNull);
    expect(declaration!.name, 'load_profiles');
    expect(declaration.parameters, <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    });
  });

  test('processLlmRequest registers tool without mutating systemInstruction', () async {
    final VertexAiLoadProfilesTool tool = VertexAiLoadProfilesTool(
      memoryService: _RecordingMemoryBankService(const <VertexAiMemoryProfile>[]),
    );
    final LlmRequest llmRequest = LlmRequest();

    await tool.processLlmRequest(
      toolContext: _buildToolContext(),
      llmRequest: llmRequest,
    );

    expect(llmRequest.config.systemInstruction, isNull);
    expect(llmRequest.config.tools, isNotNull);
    expect(llmRequest.config.tools!.first.functionDeclarations, isNotEmpty);
    expect(
      llmRequest.config.tools!.first.functionDeclarations.first.name,
      'load_profiles',
    );
    expect(llmRequest.toolsDict.containsKey('load_profiles'), isTrue);
  });
}
