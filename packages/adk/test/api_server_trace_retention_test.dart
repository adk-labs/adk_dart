import 'package:adk/src/cli/api_server.dart';
import 'package:test/test.dart';

void main() {
  group('0b7a796d2: bounded debug trace retention', () {
    test('ApiServerSpanExporter evicts oldest event IDs past limit', () {
      expect(debugTraceEventLimit, 512);
      final ApiServerSpanExporter exporter = ApiServerSpanExporter(
        null,
        3,
      );
      exporter.export(<Map<String, Object?>>[
        for (int i = 0; i < 5; i += 1)
          <String, Object?>{
            'name': 'call_llm',
            'span_id': 's$i',
            'trace_id': 't$i',
            'attributes': <String, Object?>{
              'gcp.vertex.agent.event_id': 'e$i',
            },
          },
      ]);
      expect(exporter.traceDict.keys.toList(), <String>['e2', 'e3', 'e4']);
    });

    test('InMemoryExporter caps spans and session trace index and supports gen_ai.conversation.id', () {
      expect(debugSpanLimit, 4096);
      expect(debugSessionTraceLimit, 512);
      final InMemoryExporter exporter = InMemoryExporter(null, 3, 2);
      exporter.export(<Map<String, Object?>>[
        <String, Object?>{
          'name': 'span0',
          'trace_id': 't0',
          'attributes': <String, Object?>{
            'gcp.vertex.agent.session_id': 's0',
          },
        },
        <String, Object?>{
          'name': 'span1',
          'trace_id': 't1',
          'attributes': <String, Object?>{
            'gen_ai.conversation.id': 's1',
          },
        },
        <String, Object?>{
          'name': 'span2',
          'trace_id': 't2',
          'attributes': <String, Object?>{
            'gcp.vertex.agent.session_id': 's2',
          },
        },
        <String, Object?>{
          'name': 'span3',
          'trace_id': 't2',
          'attributes': <String, Object?>{
            'gcp.vertex.agent.session_id': 's2',
          },
        },
      ]);

      // Oldest session s0 evicted by maxSessionTraces=2; oldest span0 evicted by maxSpans=3.
      expect(exporter.getFinishedSpans('s0'), isEmpty);
      expect(
        exporter.getFinishedSpans('s1').map((Map<String, Object?> s) => s['name']),
        <String>['span1'],
      );
      expect(
        exporter.getFinishedSpans('s2').map((Map<String, Object?> s) => s['name']),
        <String>['span2', 'span3'],
      );
    });
  });
}
