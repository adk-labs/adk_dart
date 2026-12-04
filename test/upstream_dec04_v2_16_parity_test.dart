import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('Unit 1: Telemetry invocation_id & workflow resume error clearing', () {
    test(
      'startAsCurrentNodeSpan and setCurrentWorkflowInvocationId stamp gcp.vertex.agent.invocation_id',
      () async {
        tracer.clear();
        await startAsCurrentNodeSpan<void>(
          'wf_node',
          (TraceSpanRecord span) async {},
          invocationId: 'inv-start-1',
        );
        expect(tracer.finishedSpans, hasLength(1));
        expect(
          tracer.finishedSpans.first.attributes[gcpVertexAgentInvocationId],
          equals('inv-start-1'),
        );

        tracer.clear();
        await startAsCurrentNodeSpan<void>(
          'wf_node_late',
          (TraceSpanRecord span) async {
            setCurrentWorkflowInvocationId('inv-late-2');
          },
        );
        expect(tracer.finishedSpans, hasLength(1));
        expect(
          tracer.finishedSpans.first.attributes[gcpVertexAgentInvocationId],
          equals('inv-late-2'),
        );
      },
    );

    test(
      'ReplayManager drops failed child from sequence barrier on direct error event',
      () {
        final Session session = Session(
          id: 's_wf_1',
          appName: 'app',
          userId: 'u_1',
          events: <Event>[
            Event(
              invocationId: 'inv_1',
              author: 'step_a',
              nodeInfo: NodeInfo(path: 'wf@1/step_a@1'),
              errorCode: 'ERR_FAIL',
              errorMessage: 'transient error',
            ),
          ],
        );
        final InvocationContext invCtx = InvocationContext(
          invocationId: 'inv_1',
          session: session,
          agent: LlmAgent(name: 'wf'),
          sessionService: InMemorySessionService(),
        );
        final Context ctx = Context(invCtx);
        final ReplayManager manager = ReplayManager();
        final ReplaySequenceBarrier barrier = manager.prepareParentSequenceBarrier(
          ctx,
          'wf@1',
        );
        expect(barrier.pending, isEmpty);
      },
    );
  });
}
