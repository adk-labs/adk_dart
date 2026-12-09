import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _SyntheticBatchSampler extends Sampler<UnstructuredSamplingResult> {
  _SyntheticBatchSampler({
    required this.exampleIds,
    required this.candidateOffset,
  });

  final List<String> exampleIds;
  final Map<String, int> batchSizes = <String, int>{};
  final int Function(BaseAgent agent) candidateOffset;

  @override
  List<String> getTrainExampleIds() => exampleIds;

  @override
  List<String> getValidationExampleIds() => const <String>[];

  @override
  Future<UnstructuredSamplingResult> sampleAndScore(
    Agent candidate, {
    ExampleSet exampleSet = ExampleSet.train,
    List<String>? batch,
    bool captureFullEvalData = false,
  }) async {
    final List<String> ids = batch ?? exampleIds;
    final String key = '${candidate.instruction}';
    batchSizes[key] = (batchSizes[key] ?? 0) + ids.length;
    final int rank = candidateOffset(candidate);
    final double score = rank / 100.0;
    return UnstructuredSamplingResult(
      scores: <String, double>{for (final String id in ids) id: score},
      data: <String, Map<String, Object?>>{
        for (final String id in ids)
          id: <String, Object?>{
            'invocations': <Map<String, Object?>>[
              <String, Object?>{
                'eval_metric_results': <Map<String, Object?>>[
                  <String, Object?>{
                    'metric_name': 'token_usage_v1',
                    'score': 10.0 + rank,
                  },
                  <String, Object?>{
                    'metric_name': 'invocation_duration_v1',
                    'score': 0.5,
                  },
                ],
              },
            ],
          },
      },
    );
  }
}

void main() {
  group('Commit Unit 4: Optimization upstream parity (Dec 9)', () {
    test('AgentTreeCloner enforces single-parent, cycle, duplicates & planner merge', () {
      final LlmAgent sharedLeaf = LlmAgent(
        name: 'leaf',
        model: 'gemini-2.5-flash',
      );
      final LlmAgent b1 = LlmAgent(name: 'b1', model: 'gemini-2.5-flash');
      final LlmAgent b2 = LlmAgent(name: 'b2', model: 'gemini-2.5-flash');
      final LlmAgent multiParentRoot = LlmAgent(
        name: 'root',
        model: 'gemini-2.5-flash',
        subAgents: <BaseAgent>[b1, b2],
      );
      expect(
        () => cloneAgentWithParams(
          multiParentRoot,
          <String, Object?>{
            'sub_agents.b1.sub_agents': <BaseAgent>[sharedLeaf],
            'sub_agents.b2.sub_agents': <BaseAgent>[sharedLeaf],
          },
        ),
        throwsArgumentError,
      );

      // Cycle detection
      final LlmAgent cyclicA = LlmAgent(name: 'a', model: 'gemini-2.5-flash');
      final LlmAgent cyclicB = LlmAgent(
        name: 'b',
        model: 'gemini-2.5-flash',
        subAgents: <BaseAgent>[cyclicA],
      );
      cyclicA.subAgents = <BaseAgent>[cyclicB];
      expect(
        () => cloneAgentWithParams(cyclicA, const <String, Object?>{}),
        throwsArgumentError,
      );

      // Duplicate sub_agents name targeted by param
      final LlmAgent dupRoot = LlmAgent(
        name: 'root',
        model: 'gemini-2.5-flash',
        subAgents: <BaseAgent>[
          LlmAgent(name: 'dup', model: 'gemini-2.5-flash'),
          LlmAgent(name: 'dup', model: 'gemini-2.5-flash'),
        ],
      );
      expect(
        () => cloneAgentWithParams(
          dupRoot,
          const <String, Object?>{'sub_agents.dup.instruction': 'x'},
        ),
        throwsArgumentError,
      );

      // BuiltInPlanner.thinkingConfig is preferred over generateContentConfig.thinkingConfig
      final LlmAgent plannerAgent = LlmAgent(
        name: 'planner_agent',
        model: 'gemini-2.5-flash',
        planner: BuiltInPlanner(
          thinkingConfig: const <String, Object?>{
            'includeThoughts': true,
            'thinkingBudget': 512,
          },
        ),
        generateContentConfig: GenerateContentConfig(
          thinkingConfig: const <String, Object?>{'thinkingBudget': 64},
        ),
      );
      final LlmAgent clonedPlanner =
          cloneAgentWithParams(
                plannerAgent,
                const <String, Object?>{
                  'generate_content_config.thinking_config.thinking_budget':
                      1024,
                },
              )
              as LlmAgent;
      final BuiltInPlanner clonedBuiltIn =
          clonedPlanner.planner! as BuiltInPlanner;
      final Map<String, Object?> tc =
          clonedBuiltIn.thinkingConfig as Map<String, Object?>;
      expect(tc['include_thoughts'], isTrue);
      expect(tc['thinking_budget'], 1024);

      // Shared AgentTool across sibling branches maps to one clone
      final LlmAgent sharedToolTarget = LlmAgent(
        name: 'shared_helper',
        model: 'gemini-2.5-flash',
      );
      final LlmAgent branchA = LlmAgent(
        name: 'a',
        model: 'gemini-2.5-flash',
        tools: <Object>[AgentTool(agent: sharedToolTarget)],
      );
      final LlmAgent branchB = LlmAgent(
        name: 'b',
        model: 'gemini-2.5-flash',
        tools: <Object>[AgentTool(agent: sharedToolTarget)],
      );
      final LlmAgent treeWithSharedTool = LlmAgent(
        name: 'root',
        model: 'gemini-2.5-flash',
        subAgents: <BaseAgent>[branchA, branchB],
      );
      final LlmAgent clonedTree =
          cloneAgentWithParams(treeWithSharedTool, const <String, Object?>{})
              as LlmAgent;
      final BaseAgent clonedTargetA =
          ((clonedTree.subAgents[0] as LlmAgent).tools.first as AgentTool)
              .agent;
      final BaseAgent clonedTargetB =
          ((clonedTree.subAgents[1] as LlmAgent).tools.first as AgentTool)
              .agent;
      expect(identical(clonedTargetA, clonedTargetB), isTrue);
      expect(identical(clonedTargetA, sharedToolTarget), isFalse);
    });

    test('GridSearchAgentOptimizerConfig validates ceilings under halving', () {
      expect(
        () => GridSearchAgentOptimizerConfig(
          paramGrid: const <String, List<Object?>>{
            'instruction': <Object?>['a', 'b'],
          },
          scheduler: GridSearchScheduler.successiveHalving,
          maxTotalTokens: 100,
        ),
        throwsArgumentError,
      );
      expect(
        () => GridSearchAgentOptimizerConfig(
          paramGrid: const <String, List<Object?>>{
            'instruction': <Object?>['a', 'b'],
          },
          scheduler: GridSearchScheduler.successiveHalving,
          maxLatencySec: 1.0,
        ),
        throwsArgumentError,
      );
    });

    test('GridSearchAgentOptimizer runs successive_halving rounds', () async {
      final List<String> exampleIds = List<String>.generate(
        64,
        (int i) => 'ex-$i',
      );
      final List<String> instructions = List<String>.generate(
        24,
        (int i) => 'cand-${i.toString().padLeft(2, '0')}',
      );
      final _SyntheticBatchSampler sampler = _SyntheticBatchSampler(
        exampleIds: exampleIds,
        candidateOffset: (BaseAgent a) =>
            int.parse((a as LlmAgent).instruction.toString().split('-').last),
      );
      final GridSearchAgentOptimizer optimizer = GridSearchAgentOptimizer(
        GridSearchAgentOptimizerConfig(
          paramGrid: <String, List<Object?>>{'instruction': instructions},
          scheduler: GridSearchScheduler.successiveHalving,
          seed: 42,
        ),
      );

      final OptimizerResult<GridSearchAgentWithScores> result = await optimizer
          .optimize(LlmAgent(name: 'root', model: 'gemini-2.5-flash'), sampler);
      expect(result.optimizedAgents, isNotEmpty);

      // Highest-scoring candidate (cand-23) saw all 64 examples; weakest saw 16.
      expect(sampler.batchSizes['cand-23'], 64);
      expect(sampler.batchSizes['cand-00'], 16);
    });
  });
}
