import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/workflow.dart' as wf_lib show RetryConfig;
import 'package:test/test.dart';

String _textFromInput(Object? input) {
  if (input is Content && input.parts.isNotEmpty) {
    return input.parts.first.text ?? '';
  }
  return '${input ?? ''}';
}

void main() {
  group('Workflow direct Graph validation parity (adk-python 2fbd38dfb)', () {
    test(
      'nested Workflow built with graph= hands its terminal output on',
      () async {
        final BaseNode innerNode = buildNode(
          (WorkflowContext ctx, Object? input) =>
              _textFromInput(input).toUpperCase(),
          name: 'inner_node',
        );
        final Graph innerGraph = Graph.fromEdgeItems(
          nodes: <BaseNode>[innerNode],
          edges: <Edge>[Edge(fromNode: START, toNode: innerNode)],
        );
        final Workflow innerWf = Workflow(name: 'inner', graph: innerGraph);

        expect(innerGraph.terminalNodes, <String>{'inner_node'});

        final BaseNode innerAgentNode = buildNode(innerWf);
        final BaseNode outerNode = buildNode(
          (WorkflowContext ctx, Object? input) => 'wrapped: $input',
          name: 'outer_node',
        );
        final Workflow outerWf = Workflow(
          name: 'outer',
          nodes: <BaseNode>[innerAgentNode, outerNode],
          edges: <Edge>[
            Edge(fromNode: START, toNode: innerAgentNode),
            Edge(fromNode: innerAgentNode, toNode: outerNode),
          ],
        );

        final InMemoryRunner runner = InMemoryRunner(agent: outerWf);
        final Session session = await runner.sessionService.createSession(
          appName: runner.appName,
          userId: 'u1',
        );
        final List<Event> events = await runner
            .runAsync(
              userId: 'u1',
              sessionId: session.id,
              newMessage: Content.userText('test'),
            )
            .toList();

        final Event innerEvent = events.firstWhere(
          (Event e) => e.author == 'inner_node',
        );
        final Event outerEvent = events.firstWhere(
          (Event e) => e.author == 'outer_node',
        );
        expect(
          outerEvent.output ?? outerEvent.content?.parts.firstOrNull?.text,
          'wrapped: TEST',
        );
        expect(
          innerEvent.nodeInfo.outputFor,
          containsAll(<String>[
            'outer@1/inner@1/inner_node@1',
            'outer@1/inner@1',
          ]),
        );
      },
    );

    test(
      'nested Workflow copied with graph= via copyWith and clone hands output on',
      () async {
        final BaseNode innerNode = buildNode(
          (WorkflowContext ctx, Object? input) =>
              _textFromInput(input).toUpperCase(),
          name: 'inner_node',
        );
        final Graph innerGraph = Graph.fromEdgeItems(
          nodes: <BaseNode>[innerNode],
          edges: <Edge>[Edge(fromNode: START, toNode: innerNode)],
        );

        final Workflow copiedViaCopyWith = Workflow(
          name: 'inner',
        ).copyWith(graph: innerGraph);
        final Workflow copiedViaClone = Workflow(
          name: 'inner',
        ).clone(update: <String, Object?>{'graph': innerGraph});

        for (final Workflow innerWf in <Workflow>[
          copiedViaCopyWith,
          copiedViaClone,
        ]) {
          final BaseNode innerAgentNode = buildNode(innerWf);
          final BaseNode outerNode = buildNode(
            (WorkflowContext ctx, Object? input) => 'wrapped: $input',
            name: 'outer_node',
          );
          final Workflow outerWf = Workflow(
            name: 'outer',
            nodes: <BaseNode>[innerAgentNode, outerNode],
            edges: <Edge>[
              Edge(fromNode: START, toNode: innerAgentNode),
              Edge(fromNode: innerAgentNode, toNode: outerNode),
            ],
          );

          final WorkflowResult result = await outerWf.runWorkflow(input: 'test');
          expect(result.outputs['inner'], 'TEST');
          expect(result.outputs['outer_node'], 'wrapped: TEST');
        }
      },
    );

    test('Workflow validates a graph passed directly', () {
      final BaseNode a = buildNode(
        (WorkflowContext ctx, Object? input) => 'A',
        name: 'a',
      );
      final BaseNode b = buildNode(
        (WorkflowContext ctx, Object? input) => 'B',
        name: 'b',
      );
      final Graph graph = Graph(
        nodes: <BaseNode>[a, b],
        edges: <Edge>[
          Edge(fromNode: START, toNode: a),
          Edge(fromNode: b, toNode: a),
        ],
      );

      expect(
        () => Workflow(name: 'wf', graph: graph),
        throwsA(
          isA<GraphValidationError>().having(
            (GraphValidationError e) => e.toString(),
            'message',
            contains('unreachable from START'),
          ),
        ),
      );
    });

    test(
      'Workflow copyWith and clone with graph reject unreachable nodes and cycles',
      () {
        final BaseNode a = buildNode(
          (WorkflowContext ctx, Object? input) => 'A',
          name: 'a',
        );
        final BaseNode b = buildNode(
          (WorkflowContext ctx, Object? input) => 'B',
          name: 'b',
        );
        final Graph unreachableGraph = Graph(
          nodes: <BaseNode>[a, b],
          edges: <Edge>[
            Edge(fromNode: START, toNode: a),
            Edge(fromNode: b, toNode: a),
          ],
        );
        final Graph cyclicGraph = Graph(
          nodes: <BaseNode>[a, b],
          edges: <Edge>[
            Edge(fromNode: START, toNode: a),
            Edge(fromNode: a, toNode: b),
            Edge(fromNode: b, toNode: a),
          ],
        );

        expect(
          () => Workflow(name: 'wf').copyWith(graph: unreachableGraph),
          throwsA(
            isA<GraphValidationError>().having(
              (GraphValidationError e) => e.toString(),
              'message',
              contains('unreachable from START'),
            ),
          ),
        );

        expect(
          () => Workflow(
            name: 'wf',
          ).clone(update: <String, Object?>{'graph': unreachableGraph}),
          throwsA(
            isA<GraphValidationError>().having(
              (GraphValidationError e) => e.toString(),
              'message',
              contains('unreachable from START'),
            ),
          ),
        );

        expect(
          () => Workflow(
            name: 'wf',
          ).clone(update: <String, Object?>{'graph': cyclicGraph}),
          throwsA(isA<GraphValidationError>()),
        );
      },
    );

    test(
      'Workflow copied with graph inherits retryConfig and computes terminalNodes',
      () {
        final BaseNode first = buildNode(
          (WorkflowContext ctx, Object? input) => '1',
          name: 'first',
        );
        final BaseNode second = buildNode(
          (WorkflowContext ctx, Object? input) => '2',
          name: 'second',
        );
        final Graph graph = Graph(
          nodes: <BaseNode>[first, second],
          edges: <Edge>[
            Edge(fromNode: START, toNode: first),
            Edge(fromNode: first, toNode: second),
          ],
        );
        const wf_lib.RetryConfig policy = wf_lib.RetryConfig(maxAttempts: 3);

        final Workflow wf = Workflow(
          name: 'wf',
          retryConfig: policy,
        ).copyWith(graph: graph);

        expect(graph.terminalNodes, <String>{'second'});
        expect(wf.nodes.length, 2);
        expect(wf.nodes[0].retryConfig?.maxAttempts, 3);
        expect(wf.nodes[1].retryConfig?.maxAttempts, 3);
      },
    );
  });
}
