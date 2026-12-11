import 'dart:async';
import 'dart:convert';
import 'dart:core';
import 'dart:core' as core show Invocation;

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _InMemorySkillGcsStore implements SkillGcsStore {
  _InMemorySkillGcsStore(this.blobs);

  final Map<String, List<int>> blobs;

  @override
  Future<List<String>> listBlobNames(
    String bucketName, {
    String? prefix,
  }) async {
    final String effectivePrefix = prefix ?? '';
    final List<String> names =
        blobs.keys.where((String k) => k.startsWith(effectivePrefix)).toList()
          ..sort();
    return names;
  }

  @override
  Future<List<int>?> downloadBlob(String bucketName, String blobName) async {
    return blobs[blobName];
  }
}

class _FakeOciClient implements OciGenAiClient {
  _FakeOciClient({this.streamEvents});

  final List<Map<String, Object?>>? streamEvents;

  @override
  Stream<Map<String, Object?>> chatStream(
    Map<String, Object?> chatDetails,
  ) async* {
    for (final Map<String, Object?> item in streamEvents ?? const []) {
      yield item;
    }
  }

  @override
  dynamic noSuchMethod(core.Invocation invocation) =>
      super.noSuchMethod(invocation);
}

void main() {
  group('Dec 11 Unit 2 parity (Tools, Skills, Models, OCI, MCP, GKE)', () {
    test('RestApiTool returns message on empty or whitespace-only 2xx body', () async {
      RestApiTool buildTool(String body, int statusCode) {
        return RestApiTool(
          name: 'empty_body_op',
          description: 'Test empty body',
          endpoint: OperationEndpoint(
            baseUrl: 'https://example.com',
            path: '/ping',
            method: 'GET',
          ),
          operation: <String, Object?>{'parameters': <Object?>[]},
          requestExecutor: ({
            required Map<String, Object?> requestParams,
          }) async {
            return RestApiResponse(statusCode: statusCode, text: body);
          },
        );
      }

      final Object? emptyRes = await buildTool('', 204).run(
        args: <String, dynamic>{},
        toolContext: ToolContext(
          InvocationContext(
            sessionService: InMemorySessionService(),
            invocationId: 'inv1',
            agent: LlmAgent(name: 'a', model: 'gemini-2.5-flash'),
            session: Session(id: 's1', appName: 'app', userId: 'u1'),
          ),
        ),
      );
      expect(emptyRes, <String, Object?>{
        'text': '',
        'message': 'The response body was empty. Status Code: 204',
      });

      final Object? whitespaceRes = await buildTool('   \n ', 200).run(
        args: <String, dynamic>{},
        toolContext: ToolContext(
          InvocationContext(
            sessionService: InMemorySessionService(),
            invocationId: 'inv2',
            agent: LlmAgent(name: 'a', model: 'gemini-2.5-flash'),
            session: Session(id: 's1', appName: 'app', userId: 'u1'),
          ),
        ),
      );
      expect(whitespaceRes, <String, Object?>{
        'text': '   \n ',
        'message': 'The response body was empty. Status Code: 200',
      });

      final Object? nonEmptyRes = await buildTool('plain ok', 200).run(
        args: <String, dynamic>{},
        toolContext: ToolContext(
          InvocationContext(
            sessionService: InMemorySessionService(),
            invocationId: 'inv3',
            agent: LlmAgent(name: 'a', model: 'gemini-2.5-flash'),
            session: Session(id: 's1', appName: 'app', userId: 'u1'),
          ),
        ),
      );
      expect(nonEmptyRes, <String, Object?>{'text': 'plain ok'});
    });

    test('GCS skill loaders support skill.md fallback and prefer SKILL.md', () async {
      final _InMemorySkillGcsStore store = _InMemorySkillGcsStore(
        <String, List<int>>{
          'skills/alpha/skill.md': utf8.encode(
            '---\nname: alpha\ndescription: lowercase manifest\n---\nBody alpha\n',
          ),
          'skills/beta/SKILL.md': utf8.encode(
            '---\nname: beta\ndescription: uppercase wins\n---\nBody beta upper\n',
          ),
          'skills/beta/skill.md': utf8.encode(
            '---\nname: beta\ndescription: lowercase loses\n---\nBody beta lower\n',
          ),
        },
      );

      final Map<String, Frontmatter> listed = await listSkillsInGcsDir(
        'bucket',
        skillsBasePath: 'skills',
        storageStore: store,
      );
      expect(listed.keys, containsAll(<String>['alpha', 'beta']));
      expect(listed['alpha']?.description, 'lowercase manifest');
      expect(listed['beta']?.description, 'uppercase wins');

      final Skill loadedAlpha = await loadSkillFromGcsDir(
        'bucket',
        'alpha',
        skillsBasePath: 'skills',
        storageStore: store,
      );
      expect(loadedAlpha.instructions, contains('Body alpha'));
    });

    test('LiteLlm omits reasoning_content for Groq provider', () async {
      Map<String, Object?>? capturedGroq;
      Map<String, Object?>? capturedCustomGroq;
      Map<String, Object?>? capturedOther;

      Future<void> runModel(
        String model,
        String customProvider,
        void Function(Map<String, Object?>) capture,
      ) async {
        final LiteLlm llm = LiteLlm(
          model: model,
          customProvider: customProvider,
          completionsInvoker: ({
            required Map<String, Object?> payload,
            required bool stream,
          }) async {
            capture(payload);
            return <Map<String, Object?>>[
              <String, Object?>{
                'choices': <Object?>[
                  <String, Object?>{
                    'message': <String, Object?>{
                      'role': 'assistant',
                      'content': 'ok',
                    },
                  },
                ],
              },
            ];
          },
        );
        await llm
            .generateContent(
              LlmRequest(
                contents: <Content>[
                  Content(
                    role: 'model',
                    parts: <Part>[
                      Part.text('secret thought', thought: true),
                      Part.text('answer'),
                    ],
                  ),
                ],
              ),
            )
            .toList();
      }

      await runModel('groq/llama-3.3-70b-versatile', '', (b) => capturedGroq = b);
      await runModel('openai/custom', 'groq', (b) => capturedCustomGroq = b);
      await runModel('openai/gpt-4o', '', (b) => capturedOther = b);

      final List<Object?> groqMsgs = capturedGroq!['messages'] as List<Object?>;
      expect((groqMsgs.first as Map)['reasoning_content'], isNull);

      final List<Object?> customGroqMsgs =
          capturedCustomGroq!['messages'] as List<Object?>;
      expect((customGroqMsgs.first as Map)['reasoning_content'], isNull);

      final List<Object?> otherMsgs = capturedOther!['messages'] as List<Object?>;
      expect((otherMsgs.first as Map)['reasoning_content'], 'secret thought');
    });

    test('OCI finish reasons map correctly and empty non-STOP replies return error', () async {
      expect(mapOciFinishReason(null), isNull);
      expect(mapOciFinishReason(''), isNull);
      expect(mapOciFinishReason('stop'), 'STOP');
      expect(mapOciFinishReason('tool_calls'), 'STOP');
      expect(mapOciFinishReason('length'), 'MAX_TOKENS');
      expect(mapOciFinishReason('content_filter'), 'SAFETY');
      expect(mapOciFinishReason('unknown_reason'), 'FINISH_REASON_UNSPECIFIED');

      final LlmResponse nonStreamErr = ociResponseToLlmResponse(<String, Object?>{
        'chatResponse': <String, Object?>{
          'choices': <Object?>[
            <String, Object?>{
              'finishReason': 'length',
              'message': <String, Object?>{'content': <Object?>[]},
            },
          ],
        },
      });
      expect(nonStreamErr.errorCode, 'MAX_TOKENS');
      expect(nonStreamErr.finishReason, 'MAX_TOKENS');

      final OCIGenAILlm llm = OCIGenAILlm(
        model: 'cohere.command-r-plus',
        compartmentId: 'ocid1.compartment',
        client: _FakeOciClient(
          streamEvents: <Map<String, Object?>>[
            <String, Object?>{'finishReason': 'content_filter'},
          ],
        ),
      );
      final List<LlmResponse> streamed = await llm
          .generateContent(
            LlmRequest(contents: <Content>[Content.userText('hi')]),
            stream: true,
          )
          .toList();
      expect(streamed.last.errorCode, 'SAFETY');
      expect(streamed.last.finishReason, 'SAFETY');
    });

    test('SessionContext.close drains cleanly on close timeout without hanging', () async {
      final Completer<void> neverCompletes = Completer<void>();
      final SessionContext<String> ctx = SessionContext<String>(
        startSession: () async => 'session_1',
        closeSession: (_) => neverCompletes.future,
      );
      expect(await ctx.start(), 'session_1');
      await expectLater(
        ctx.close(timeout: const Duration(milliseconds: 20)),
        completes,
      );
    });

    test('GkeCodeExecutor sandbox config supports sandboxWarmpool, deprecated template, and validation', () {
      final GkeCodeExecutor warmpoolExec = GkeCodeExecutor(
        executorType: 'sandbox',
        sandboxWarmpool: 'my-warmpool',
        sandboxGatewayName: 'my-gateway',
      );
      expect(warmpoolExec.resolveSandboxWarmpool(), 'my-warmpool');

      final GkeCodeExecutor fallbackExec = GkeCodeExecutor(
        executorType: 'sandbox',
        sandboxTemplate: 'legacy-template',
      );
      expect(fallbackExec.resolveSandboxWarmpool(), 'legacy-template');

      expect(
        () => GkeCodeExecutor(
          executorType: 'sandbox',
          sandboxWarmpool: '   ',
        ),
        throwsArgumentError,
      );

      expect(
        () => GkeCodeExecutor(
          executorType: 'sandbox',
          sandboxWarmpool: 'pool',
          sandboxGatewayName: 'gw',
          sandboxConnectionConfig: Object(),
        ),
        throwsArgumentError,
      );
    });
  });
}
