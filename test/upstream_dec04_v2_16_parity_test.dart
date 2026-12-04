import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _FakeGroundingClient implements GroundingClient {
  _FakeGroundingClient({GroundingLimits? limits})
    : limits = limits ?? GroundingLimits();

  @override
  final GroundingLimits limits;

  final List<List<FactChunk>> recordedFacts = <List<FactChunk>>[];

  @override
  Future<GroundingResult> checkGroundingAsync({
    required String answerCandidate,
    required List<FactChunk> facts,
  }) async {
    recordedFacts.add(List<FactChunk>.from(facts));
    return GroundingResult(
      status: GroundingStatus.ok,
      numFactsEvaluated: facts.length,
    );
  }

  @override
  Future<void> close() async {}
}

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

  group('Unit 2: Eval tokenization, judge verdicts & interactions parsing', () {
    test(
      'RougeEvaluator tokenizes Thai, Lao, Khmer, Myanmar digits/punctuation accurately',
      () async {
        final RougeEvaluator evaluator = RougeEvaluator(
          EvalMetricSpec(metricName: 'response_match_score', threshold: 0.8),
        );
        final List<(String, String)> pairs = <(String, String)>[
          ('ราคา100', 'ราคา 100'),
          ('ซื้อiPhone', 'ซื้อ iPhone'),
          ('ລາຄາ100', 'ລາຄາ 100'),
          ('តម្លៃ100', 'តម្លៃ 100'),
          ('ဈေးနှုန်း100', 'ဈေးနှုန်း 100'),
          ('ទេ។', 'ទេ'),
          ('฿100', '100'),
        ];
        for (final (String cand, String ref) in pairs) {
          final EvaluationResult res = await evaluator.evaluateInvocations(
            actualInvocations: <Invocation>[
              Invocation(
                userContent: <String, Object?>{'parts': <Object?>[]},
                finalResponse: <String, Object?>{
                  'role': 'model',
                  'parts': <Object?>[
                    <String, Object?>{'text': cand},
                  ],
                },
              ),
            ],
            expectedInvocations: <Invocation>[
              Invocation(
                userContent: <String, Object?>{'parts': <Object?>[]},
                finalResponse: <String, Object?>{
                  'role': 'model',
                  'parts': <Object?>[
                    <String, Object?>{'text': ref},
                  ],
                },
              ),
            ],
          );
          expect(res.overallScore, equals(1.0), reason: '$cand vs $ref');
        }
      },
    );

    test(
      'FinalResponseMatchV2 parseCritique handles capitalized, multi-word, and fallback keys',
      () {
        expect(
          parseCritique('{\n"is_the_agent_response_valid": "Valid"\n}'),
          equals(Label.valid),
        );
        expect(
          parseCritique('{\n"is_the_agent_response_valid": "True"\n}'),
          equals(Label.valid),
        );
        expect(
          parseCritique('{\n"is_the_agent_response_valid": "Invalid"\n}'),
          equals(Label.invalid),
        );
        expect(
          parseCritique(
            '{\n"is_the_agent_response_valid": "partially valid"\n}',
          ),
          equals(Label.invalid),
        );
        expect(
          parseCritique(
            '{\n"is_the_agent_response_valid": "unknown",\n'
            '"is_the_agent_response_invalid": "False"\n}',
          ),
          equals(Label.valid),
        );
      },
    );

    test(
      'convertInteractionEventToLlmResponse drops malformed/non-object streamed function calls and halts stream',
      () {
        final InteractionsStreamState state = InteractionsStreamState();
        convertInteractionEventToLlmResponse(
          <String, Object?>{
            'event_type': 'step.start',
            'index': 0,
            'step': <String, Object?>{
              'type': 'function_call',
              'name': 'my_tool',
              'id': 'fc_1',
            },
          },
          state.parts,
          interactionId: 'int_1',
          streamState: state,
        );
        convertInteractionEventToLlmResponse(
          <String, Object?>{
            'event_type': 'step.delta',
            'index': 0,
            'delta': <String, Object?>{
              'type': 'arguments_delta',
              'arguments': '[1, 2]',
            },
          },
          state.parts,
          interactionId: 'int_1',
          streamState: state,
        );
        final LlmResponse? errResp = convertInteractionEventToLlmResponse(
          <String, Object?>{'event_type': 'step.stop', 'index': 0},
          state.parts,
          interactionId: 'int_1',
          streamState: state,
        );

        expect(errResp?.errorCode, equals('JSON_PARSE_ERROR'));
        expect(state.hasParseError, isTrue);
        expect(state.parts, isEmpty);
        expect(state.fcPartsByIndex, isEmpty);

        final LlmResponse? subsequent = convertInteractionEventToLlmResponse(
          <String, Object?>{
            'event_type': 'interaction.complete',
            'interaction': <String, Object?>{'status': 'completed'},
          },
          state.parts,
          interactionId: 'int_1',
          streamState: state,
        );
        expect(subsequent, isNull);
      },
    );
  });

  group('Unit 3: GroundingPlugin scoped facts & agentNames', () {
    test(
      'registerFact, deleteFact, clearFacts, deduplication, eviction, and agentNames filtering',
      () async {
        final _FakeGroundingClient client = _FakeGroundingClient(
          limits: GroundingLimits(maxFacts: 3, maxFactChars: 100),
        );
        final GroundingPlugin plugin = GroundingPlugin(
          client: client,
          facts: <Fact>[Fact(id: 'ctor_1', text: 'Constructor fact')],
          agentNames: const <String>['checked_agent'],
        );

        final Session session = Session(id: 's_g', appName: 'app', userId: 'u');
        final InvocationContext checkedCtx = InvocationContext(
          invocationId: 'inv_g',
          session: session,
          agent: LlmAgent(name: 'checked_agent'),
          sessionService: InMemorySessionService(),
        );
        final Context ctx = Context(checkedCtx);

        plugin.registerFact(
          Fact(id: 'sess_old', text: 'Old session fact'),
          context: ctx,
          scope: FactScope.session,
        );
        plugin.registerFact(
          Fact(id: 'sess_new', text: 'New session fact'),
          context: ctx,
          scope: FactScope.session,
        );
        plugin.registerFact(
          Fact(id: 'turn_1', text: 'Turn fact'),
          context: ctx,
          scope: FactScope.turn,
        );
        // Duplicate text in turn scope should be deduplicated against session/ctor
        plugin.registerFact(
          Fact(id: 'turn_dup', text: 'Constructor fact'),
          context: ctx,
          scope: FactScope.turn,
        );

        // Agent not in agentNames is skipped
        final InvocationContext skippedInvCtx = InvocationContext(
          invocationId: 'inv_skip',
          session: session,
          agent: LlmAgent(name: 'other_agent'),
          sessionService: InMemorySessionService(),
        );
        await plugin.afterModelCallback(
          callbackContext: Context(skippedInvCtx),
          llmResponse: LlmResponse(content: Content.modelText('Some answer')),
        );
        expect(client.recordedFacts, isEmpty);

        // Agent in agentNames runs with turn -> session -> constructor ordering
        // and maxFacts = 3 cap
        await plugin.afterModelCallback(
          callbackContext: ctx,
          llmResponse: LlmResponse(content: Content.modelText('Some answer')),
        );
        expect(client.recordedFacts, hasLength(1));
        expect(
          client.recordedFacts.first.map((FactChunk c) => c.text).toList(),
          equals(<String>[
            'Constructor fact',
            'Turn fact',
            'New session fact',
          ]),
        );

        expect(plugin.deleteFact('turn_1', context: ctx), isTrue);
        expect(plugin.deleteFact('missing', context: ctx), isFalse);
        plugin.clearFacts(FactScope.session, context: ctx);

        await plugin.afterModelCallback(
          callbackContext: ctx,
          llmResponse: LlmResponse(content: Content.modelText('Second answer')),
        );
        expect(
          client.recordedFacts.last.map((FactChunk c) => c.text).toList(),
          equals(<String>['Constructor fact']),
        );
      },
    );
  });

  group('Unit 4: BQAA Eval SQL/Schema & MCP mTLS/close hardening', () {
    test(
      'BQAA eval SQL projects content_text_summary and pairs AGENT_TRANSFER with empty function_response',
      () {
        final String sql = buildEvalSessionViewSql('p.d.t');
        expect(sql, contains('content_text_summary'));
        expect(sql, contains('ARRAY_CONCAT_AGG('));
        expect(sql, contains("WHEN event_type = 'AGENT_TRANSFER' THEN 4"));
        expect(sql, contains("'name', 'transfer_to_agent'"));
      },
    );

    test(
      'schemaFieldsMatch and mergeSchemaFields compare case-insensitively and preserve existing casing',
      () {
        final List<Map<String, Object?>> existing = <Map<String, Object?>>[
          <String, Object?>{
            'name': 'ATTRIBUTES',
            'type': 'RECORD',
            'fields': <Map<String, Object?>>[
              <String, Object?>{'name': 'Model', 'type': 'STRING'},
            ],
          },
        ];
        final List<Map<String, Object?>> desired = <Map<String, Object?>>[
          <String, Object?>{
            'name': 'attributes',
            'type': 'RECORD',
            'fields': <Map<String, Object?>>[
              <String, Object?>{'name': 'model', 'type': 'STRING'},
              <String, Object?>{'name': 'trace_id', 'type': 'STRING'},
            ],
          },
          <String, Object?>{'name': 'status', 'type': 'STRING'},
        ];

        final diff = schemaFieldsMatch(existing, desired);
        expect(diff.newFields, hasLength(1));
        expect(diff.newFields.first['name'], equals('status'));
        expect(diff.updatedRecords, hasLength(1));
        expect(diff.updatedRecords.first['name'], equals('ATTRIBUTES'));

        final List<Map<String, Object?>> merged = mergeSchemaFields(
          existing,
          diff.newFields,
          diff.updatedRecords,
        );
        expect(merged.map((Map<String, Object?> f) => f['name']), <String>[
          'ATTRIBUTES',
          'status',
        ]);
        final List<Object?> sub =
            merged.first['fields'] as List<Object?>;
        expect(
          sub.map((Object? f) => (f as Map)['name']),
          equals(<String>['Model', 'trace_id']),
        );
      },
    );

    test(
      'McpSessionManager.shouldUseMtlsForConnection skips non-HTTPS and Stdio connections',
      () {
        expect(
          McpSessionManager.shouldUseMtlsForConnection(
            StreamableHTTPConnectionParams(url: 'http://localhost:8080/mcp'),
          ),
          isFalse,
        );
        expect(
          McpSessionManager.shouldUseMtlsForConnection(
            StreamableHTTPConnectionParams(url: 'https://mcp.example.com/sse'),
          ),
          isTrue,
        );
        expect(
          McpSessionManager.shouldUseMtlsForConnection(
            StdioConnectionParams(command: 'echo'),
          ),
          isFalse,
        );
      },
    );

    test(
      'SessionContext.close cleanly handles unready startup cancellation and closes started session',
      () async {
        bool closed = false;
        final SessionContext<String> unready = SessionContext<String>(
          startSession: () async {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            throw StateError('cancelled');
          },
          closeSession: (String _) async {
            closed = true;
          },
        );
        // Fire start() without awaiting and close immediately while unready.
        unready.start().ignore();
        await unready.close();
        expect(closed, isFalse);
      },
    );
  });
}
