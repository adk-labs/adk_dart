import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _NoOpA2aModel extends BaseLlm {
  _NoOpA2aModel() : super(model: 'gemini-2.5-flash');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(content: Content.modelText('ok'), turnComplete: true);
  }
}

class _StubA2aClient extends A2aClient {
  _StubA2aClient(this.response);

  final Object response;

  @override
  Stream<Object> sendMessage({
    required A2aMessage request,
    Map<String, Object?>? requestMetadata,
    A2aClientCallContext? context,
  }) async* {
    yield response;
  }
}

class _StubA2aClientFactory extends A2aClientFactory {
  _StubA2aClientFactory(this.response);

  final Object response;

  @override
  A2aClient create(AgentCard agentCard) => _StubA2aClient(response);
}

void main() {
  group('FileUriPolicy unit parity (adk-python cd370b4d6, c6e23e1e7)', () {
    test('default policy admits no URIs and uses placeholder action', () {
      expect(defaultFileUriPolicy.onDisallowed, DisallowedAction.placeholder);
      expect(
        defaultFileUriPolicy.isAllowed(
          const FileUriContext(uri: 'https://example.com/a.pdf'),
        ),
        isFalse,
      );
      expect(
        defaultFileUriPolicy.isAllowed(
          const FileUriContext(uri: 'gs://my-bucket/a.pdf'),
        ),
        isFalse,
      );
      expect(
        defaultFileUriPolicy.isAllowed(
          const FileUriContext(uri: 'files/abc-123'),
        ),
        isFalse,
      );
    });

    test('allowPrefixes matches normalized scheme, authority, and path prefix', () {
      final FileUriPolicy policy = FileUriPolicy.allowPrefixes(<String>[
        'https://cdn.example.com/uploads/',
        'gs://trusted-bucket/docs/',
      ]);

      expect(
        policy.isAllowed(
          const FileUriContext(uri: 'HTTPS://CDN.Example.com/uploads/a.png'),
        ),
        isTrue,
      );
      expect(
        policy.isAllowed(
          const FileUriContext(uri: 'https://cdn.example.com/other/a.png'),
        ),
        isFalse,
      );
      expect(
        policy.isAllowed(
          const FileUriContext(uri: 'gs://trusted-bucket/docs/a?b#c.pdf'),
        ),
        isTrue,
      );
      expect(
        policy.isAllowed(
          const FileUriContext(uri: 'gs://other-bucket/docs/a.pdf'),
        ),
        isFalse,
      );
    });

    test('prefix validation rejects unsafe or non-directory prefixes', () {
      for (final String bad in <String>[
        'relative/path/',
        'file:///etc/',
        'https://example.com/no-trailing-slash',
        'https://example.com/dir/?q=1',
        'https://example.com/dir/#frag',
        'https://localhost/dir/',
        'https://169.254.169.254/dir/',
        'https://example.com/a/../b/',
      ]) {
        expect(
          () => FileUriPolicy(allowedPrefixes: <String>[bad]),
          throwsArgumentError,
          reason: 'Prefix should be rejected: $bad',
        );
      }
    });

    test('denies dangerous schemes, hosts, IPs, and path traversals even with allowAll', () {
      final FileUriPolicy allowAll = FileUriPolicy.allowAll();

      for (final String badUri in <String>[
        'file:///etc/passwd',
        'data:text/plain,hi',
        'javascript:alert(1)',
        'ftp://example.com/a',
        'jar:https://example.com/a.jar!/x',
        'https://localhost/a.pdf',
        'https://sub.localhost/a.pdf',
        'https://metadata.google.internal/computeMetadata/v1/',
        'https://169.254.169.254/latest/meta-data/',
        'https://0x7f000001/a',
        'https://[::1]/a',
        'https://user@example.com/a',
        'https://example.com/a/../b',
        'https://example.com/a/%2e%2e/b',
        'https://example.com/a/%252e%252e/b',
        'https://example.com/a/%252525252e/b',
        'https://example.com/a//b',
        'https://example.com/a\\b',
        'https://example.com/a\nb',
        'gs://-bad/obj',
        'gs://b/obj',
        'gs://bad!bucket/obj',
      ]) {
        expect(
          allowAll.isAllowed(FileUriContext(uri: badUri)),
          isFalse,
          reason: 'Should deny unsafe URI even under allowAll: $badUri',
        );
      }

      expect(
        allowAll.isAllowed(const FileUriContext(uri: 'files/abc-123')),
        isTrue,
      );
      expect(
        allowAll.isAllowed(const FileUriContext(uri: 'file-xyz_123')),
        isTrue,
      );
      expect(
        allowAll.isAllowed(const FileUriContext(uri: 'assistant-xyz_123')),
        isTrue,
      );
      expect(
        allowAll.isAllowed(
          const FileUriContext(uri: 'https://example.com/ok/a.pdf'),
        ),
        isTrue,
      );
    });

    test('predicate, equality, and hashCode work as expected', () {
      bool onlyPdf(FileUriContext ctx) => ctx.mimeType == 'application/pdf';
      final FileUriPolicy p1 = FileUriPolicy(
        allowedPrefixes: <String>['https://example.com/a/'],
        predicate: onlyPdf,
        onDisallowed: DisallowedAction.drop,
      );
      final FileUriPolicy p2 = FileUriPolicy(
        allowedPrefixes: <String>['https://example.com/a/'],
        predicate: onlyPdf,
        onDisallowed: DisallowedAction.drop,
      );
      expect(p1, equals(p2));
      expect(p1.hashCode, equals(p2.hashCode));
      expect(
        p1.isAllowed(
          const FileUriContext(
            uri: 'https://other.com/x.pdf',
            mimeType: 'application/pdf',
          ),
        ),
        isTrue,
      );
      expect(
        p1.isAllowed(
          const FileUriContext(
            uri: 'https://other.com/x.txt',
            mimeType: 'text/plain',
          ),
        ),
        isFalse,
      );
    });
  });

  group('Part, Request, Event converters & Executor/RemoteA2aAgent enforcement', () {
    test('convertA2aPartToGenaiPart placeholder sanitizes name/mime and truncates', () {
      final String longName = 'a' * 200;
      final A2aPart part = A2aPart.fileUri(
        'https://evil.example/secret.pdf',
        mimeType: 'application/pdf\n"\\',
        name: '$longName\r\n"\\',
      );

      final Object? converted = convertA2aPartToGenaiPart(part);
      expect(converted, isA<Part>());
      final Part textPart = converted! as Part;
      expect(isFileUriPlaceholder(textPart), isTrue);
      expect(textPart.text, startsWith('[A2A file reference not loaded:'));
      expect(textPart.text, isNot(contains('evil.example')));
      expect(textPart.text, isNot(contains('\n')));
      expect(textPart.text, contains('mime="application/pdf"'));
    });

    test('drop and reject actions behave correctly on disallowed file URIs', () {
      final A2aPart part = A2aPart.fileUri(
        'https://evil.example/secret.pdf',
        mimeType: 'application/pdf',
        name: 'secret.pdf',
      );

      expect(
        convertA2aPartToGenaiPart(
          part,
          fileUriPolicy: FileUriPolicy(onDisallowed: DisallowedAction.drop),
        ),
        isNull,
      );

      expect(
        () => convertA2aPartToGenaiPart(
          part,
          fileUriPolicy: FileUriPolicy(onDisallowed: DisallowedAction.reject),
        ),
        throwsA(isA<DisallowedFileUriError>()),
      );
    });

    test('function_response parts filter disallowed file URIs', () {
      final Part frPart = Part(
        functionResponse: FunctionResponse(
          name: 'fetch_doc',
          response: <String, dynamic>{'status': 'ok'},
          parts: <Part>[
            Part.fromFileData(
              fileUri: 'https://allowed.example/ok/a.pdf',
              mimeType: 'application/pdf',
            ),
            Part.fromFileData(
              fileUri: 'https://blocked.example/secret.pdf',
              mimeType: 'application/pdf',
            ),
            Part.text('kept text'),
          ],
        ),
      );
      final A2aPart a2aFr = convertGenaiPartToA2aPart(frPart)! as A2aPart;

      final Part converted =
          convertA2aPartToGenaiPart(
                a2aFr,
                fileUriPolicy: FileUriPolicy.allowPrefixes(<String>[
                  'https://allowed.example/ok/',
                ]),
              )!
              as Part;
      final List<Part> frParts = converted.functionResponse!.parts!;
      expect(frParts, hasLength(2));
      expect(frParts[0].fileData?.fileUri, 'https://allowed.example/ok/a.pdf');
      expect(frParts[1].text, 'kept text');

      expect(
        () => convertA2aPartToGenaiPart(
          a2aFr,
          fileUriPolicy: FileUriPolicy(onDisallowed: DisallowedAction.reject),
        ),
        throwsA(isA<DisallowedFileUriError>()),
      );
    });

    test('request converter strips file URI placeholders when functionResponse is present', () {
      final A2aRequestContext request = A2aRequestContext(
        taskId: 't1',
        contextId: 'c1',
        message: A2aMessage(
          messageId: 'm1',
          role: A2aRole.user,
          parts: <A2aPart>[
            A2aPart.fileUri('https://blocked.example/a.pdf', name: 'a.pdf'),
            A2aPart.data(
              <String, Object?>{
                'name': 'tool_a',
                'response': <String, Object?>{'done': true},
              },
              metadata: <String, Object?>{
                getAdkMetadataKey(a2aDataPartMetadataTypeKey):
                    a2aDataPartMetadataTypeFunctionResponse,
              },
            ),
          ],
        ),
      );

      final AgentRunRequest runReq = convertA2aRequestToAgentRunRequest(
        request,
      );
      expect(runReq.newMessage?.parts, hasLength(1));
      expect(runReq.newMessage?.parts.single.functionResponse?.name, 'tool_a');
    });

    test('event converter does not turn file URI placeholder into synthetic HITL prompt', () {
      final A2aTask task = A2aTask(
        id: 't1',
        contextId: 'c1',
        status: A2aTaskStatus(
          state: A2aTaskState.inputRequired,
          message: A2aMessage(
            messageId: 'm1',
            role: A2aRole.agent,
            parts: <A2aPart>[
              A2aPart.fileUri('https://blocked.example/form.pdf', name: 'form'),
            ],
          ),
        ),
      );

      final Event event = convertA2aTaskToEvent(task);
      expect(event.getFunctionCalls(), isEmpty);
      expect(event.content?.parts.single.text, startsWith('[A2A file reference'));
    });

    test('A2aAgentExecutorConfig and A2aRemoteAgentConfig reject both fileUriPolicy and custom a2aPartConverter', () {
      Object? customConverter(A2aPart part) => null;

      expect(
        () => A2aAgentExecutorConfig(
          a2aPartConverter: customConverter,
          fileUriPolicy: defaultFileUriPolicy,
        ),
        throwsArgumentError,
      );

      expect(
        () => RemoteA2aAgent(
          name: 'remote',
          agentCard: AgentCard(
            name: 'remote',
            description: 'Remote test agent',
            url: 'https://example.com',
            version: '1.0.0',
          ),
          a2aPartConverter: customConverter,
          config: A2aRemoteAgentConfig(fileUriPolicy: defaultFileUriPolicy),
        ),
        throwsArgumentError,
      );
    });

    test('A2aAgentExecutor throws A2aInvalidParamsError before enqueueing submitted on REJECT', () async {
      final LlmAgent agent = LlmAgent(name: 'a', model: _NoOpA2aModel());
      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      final A2aAgentExecutor executor = A2aAgentExecutor(
        runner: runner,
        config: A2aAgentExecutorConfig(
          fileUriPolicy: FileUriPolicy(onDisallowed: DisallowedAction.reject),
        ),
      );

      final InMemoryA2aEventQueue queue = InMemoryA2aEventQueue();
      final A2aRequestContext ctx = A2aRequestContext(
        taskId: 't-reject',
        contextId: 'c-reject',
        message: A2aMessage(
          messageId: 'm-reject',
          role: A2aRole.user,
          parts: <A2aPart>[A2aPart.fileUri('https://blocked.example/a.pdf')],
        ),
      );

      await expectLater(
        () => executor.execute(ctx, queue),
        throwsA(isA<A2aInvalidParamsError>()),
      );
      expect(queue.events, isEmpty);
    });

    test('RemoteA2aAgent applies config.fileUriPolicy to incoming A2A file URIs', () async {
      final A2aMessage response = A2aMessage(
        messageId: 'resp-1',
        role: A2aRole.agent,
        contextId: 'ctx-1',
        parts: <A2aPart>[
          A2aPart.fileUri('https://allowed.example/docs/report.pdf', name: 'r'),
          A2aPart.fileUri('https://blocked.example/secret.pdf', name: 's'),
        ],
      );

      final RemoteA2aAgent remote = RemoteA2aAgent(
        name: 'remote',
        agentCard: AgentCard(
          name: 'remote',
          description: 'Remote test agent',
          url: 'https://example.com',
          version: '1.0.0',
        ),
        a2aClientFactory: _StubA2aClientFactory(response),
        config: A2aRemoteAgentConfig(
          fileUriPolicy: FileUriPolicy.allowPrefixes(<String>[
            'https://allowed.example/docs/',
          ]),
        ),
      );

      final InMemoryRunner runner = InMemoryRunner(agent: remote);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
      );
      final List<Event> events = await runner
          .runAsync(
            userId: 'u1',
            sessionId: session.id,
            newMessage: Content.userText('hi'),
          )
          .toList();

      final Event agentEvent = events.firstWhere(
        (Event e) => e.author == 'remote',
      );
      final List<Part> parts = agentEvent.content!.parts;
      expect(parts, hasLength(2));
      expect(
        parts[0].fileData?.fileUri,
        'https://allowed.example/docs/report.pdf',
      );
      expect(isFileUriPlaceholder(parts[1]), isTrue);
    });
  });
}
