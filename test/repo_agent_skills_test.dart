import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/live.dart' as live;
import 'package:test/test.dart';

void main() {
  group('Repository .agents/skills validation & snippet verification', () {
    const List<String> expectedSkills = <String>[
      'adk-dart-setup',
      'adk-dart-agent-builder',
      'flutter-adk-ui-builder',
      'adk-dart-debug',
      'adk-dart-architecture',
    ];

    test('validates all skill directories in .agents/skills and .claude/skills', () {
      for (final String skillName in expectedSkills) {
        final String skillPath = '.agents/skills/$skillName';
        final List<String> problems = validateSkillDir(skillPath);
        expect(
          problems,
          isEmpty,
          reason: 'Skill $skillName had validation problems: $problems',
        );

        final Skill skill = loadSkillFromDir(skillPath);
        expect(skill.name, skillName);
        expect(skill.description, isNotEmpty);
        expect(skill.instructions, isNotEmpty);
      }

      // Verify .claude/skills symlink resolves all skills too
      for (final String skillName in expectedSkills) {
        final File claudeSkillMd = File('.claude/skills/$skillName/SKILL.md');
        expect(claudeSkillMd.existsSync(), isTrue);
      }

      // Verify AGENTS.md lists all expected skills
      final String agentsMd = File('AGENTS.md').readAsStringSync();
      for (final String skillName in expectedSkills) {
        expect(agentsMd, contains(skillName));
      }
    });

    test('verifies adk-dart-agent-builder workflow, toolset, and eval signatures', () async {
      final FunctionNode fetchA = FunctionNode(
        name: 'fetch_a',
        function: (WorkflowContext ctx, Object? nodeInput) async =>
            <String, Object?>{'a': 10},
      );
      final FunctionNode fetchB = FunctionNode(
        name: 'fetch_b',
        function: (WorkflowContext ctx, Object? nodeInput) async =>
            <String, Object?>{'b': 20},
      );
      final JoinNode join = JoinNode(name: 'join_ab');
      final FunctionNode combine = FunctionNode(
        name: 'combine',
        function: (WorkflowContext ctx, Object? nodeInput) async {
          final Map<String, Object?> inputs =
              (nodeInput as Map?)?.cast<String, Object?>() ??
              <String, Object?>{};
          return <String, Object?>{'sum': 30, 'inputs': inputs};
        },
      );

      final Workflow workflow = Workflow.build(
        name: 'parallel_pipeline',
        nodes: <BaseNode>[fetchA, fetchB, join, combine],
        buildEdges: (EdgesBuilder g) {
          g
              .fromStart()
              .thenGroup(<Object>[fetchA, fetchB])
              .joinTo(join)
              .then(combine);
        },
      );

      final WorkflowResult result = await workflow.runWorkflow(input: 'start');
      expect(result.nodeStates['combine']?.status, NodeStatus.completed);
      expect((result.outputs['combine'] as Map<String, Object?>)['sum'], 30);

      // Verify WorkflowTool and NodeTool wrappers
      final WorkflowTool wfTool = WorkflowTool(workflow: workflow);
      final NodeTool nodeTool = NodeTool(node: fetchA);
      expect(wfTool.name, 'parallel_pipeline');
      expect(nodeTool.name, 'fetch_a');

      // Verify StdioConnectionParams uses `arguments:`
      final StdioConnectionParams stdioParams = StdioConnectionParams(
        command: 'npx',
        arguments: <String>['-y', '@modelcontextprotocol/server-filesystem'],
      );
      expect(stdioParams.arguments, isNotEmpty);

      // Verify SkillToolset and ToolSearchToolset constructors
      final SkillToolset skillToolset = SkillToolset(
        skills: <Skill>[
          loadSkillFromDir('.agents/skills/adk-dart-agent-builder'),
        ],
        discoveryMode: SkillDiscoveryMode.lazy,
        lifecycleConfig: SkillLifecycleConfig(enabled: true),
      );
      expect(skillToolset, isNotNull);

      final ToolSearchToolset toolSearch = ToolSearchToolset(
        tools: <Object>[nodeTool],
        config: const ToolSearchConfig(maxResults: 5),
      );
      expect(toolSearch, isNotNull);

      // Verify EventsCompactionConfig rule (tokenThreshold + eventRetentionSize together)
      final EventsCompactionConfig compactionConfig = EventsCompactionConfig(
        compactionInterval: 10,
        overlapSize: 2,
        tokenThreshold: 64000,
        eventRetentionSize: 10,
      );
      expect(compactionConfig.tokenThreshold, 64000);

      // Verify Multi-Run Evaluation Aggregator signature
      final List<MultiRunCaseResult> multiRunResults =
          EvalCaseResultMultiRunAggregator.aggregate(
        <EvalCaseResult>[],
        multiRunConfig: MultiRunConfig(
          numRuns: 3,
          crossRunCriteria: <MultiRunCriterion>[
            PassKMultiRunCriterion(method: 'pass_at_k', k: 2, threshold: 0.8),
            PassKMultiRunCriterion(method: 'pass_hat_k', k: 2, threshold: 0.5),
          ],
        ),
      );
      expect(multiRunResults, isEmpty);
    });

    test('verifies skill mirror directories match .agents/skills byte-for-byte', () {
      const Map<String, String> mirrorPaths = <String, String>{
        'adk-dart-setup': 'skills/adk-dart-setup',
        'adk-dart-agent-builder': 'skills/adk-dart-agent-builder',
        'adk-dart-architecture': 'skills/adk-dart-architecture',
        'adk-dart-debug': 'skills/adk-dart-debug',
        'flutter-adk-ui-builder': 'packages/flutter_adk/skills/flutter-adk-ui-builder',
      };

      for (final MapEntry<String, String> entry in mirrorPaths.entries) {
        final Directory sourceDir = Directory('.agents/skills/${entry.key}');
        final Directory mirrorDir = Directory(entry.value);
        expect(sourceDir.existsSync(), isTrue);
        expect(
          mirrorDir.existsSync(),
          isTrue,
          reason: 'Missing mirror directory ${entry.value}',
        );

        final Map<String, List<int>> sourceFiles = <String, List<int>>{};
        for (final FileSystemEntity entity in sourceDir.listSync(recursive: true)) {
          if (entity is File && !entity.path.endsWith('.DS_Store')) {
            final String rel = entity.path.substring(sourceDir.path.length + 1);
            sourceFiles[rel] = entity.readAsBytesSync();
          }
        }
        final Map<String, List<int>> mirrorFiles = <String, List<int>>{};
        for (final FileSystemEntity entity in mirrorDir.listSync(recursive: true)) {
          if (entity is File && !entity.path.endsWith('.DS_Store')) {
            final String rel = entity.path.substring(mirrorDir.path.length + 1);
            mirrorFiles[rel] = entity.readAsBytesSync();
          }
        }

        expect(
          mirrorFiles.keys.toSet(),
          sourceFiles.keys.toSet(),
          reason: 'File set mismatch between .agents/skills/${entry.key} and ${entry.value}',
        );
        for (final String rel in sourceFiles.keys) {
          expect(
            mirrorFiles[rel],
            sourceFiles[rel],
            reason: 'Content drift in ${entry.value}/$rel vs .agents/skills/${entry.key}/$rel',
          );
        }
      }
    });

    test('verifies 2026.12.26 updated API signatures documented in skills', () {
      final ToolOutputClippingPlugin clippingPlugin = ToolOutputClippingPlugin();
      expect(clippingPlugin.name, 'tool_output_clipping_plugin');

      final ToolCallIntegrityPlugin integrityPlugin = ToolCallIntegrityPlugin(
        'test-secret-key',
      );
      expect(integrityPlugin.name, 'tool_call_integrity');

      final TimeToFirstResponseTokenV1Evaluator ttftEvaluator =
          TimeToFirstResponseTokenV1Evaluator();
      expect(ttftEvaluator, isNotNull);

      final EvalConfig sseEvalConfig = EvalConfig(enableSseStreaming: true);
      expect(sseEvalConfig.enableSseStreaming, isTrue);
      expect(
        PrebuiltMetricNames.timeToFirstResponseTokenV1,
        'time_to_first_response_token_v1',
      );

      final ApiRegistry registry = ApiRegistry(
        apiRegistryProjectId: 'p',
        headerProvider: (ReadonlyContext _) async => <String, String>{},
      );
      expect(registry.apiRegistryProjectId, 'p');

      withTemporaryFeatureOverride(FeatureName.cascadeLive, true, () {
        final live.CascadeLive cascade = live.CascadeLive(
          model: 'gemini-2.5-flash',
          stt: live.GeminiSTT(),
          tts: live.GeminiTTS(),
        );
        expect(cascade.model, 'gemini-2.5-flash');
      });
    });
  });
}
