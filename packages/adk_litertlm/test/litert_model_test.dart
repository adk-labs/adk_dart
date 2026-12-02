import 'dart:async';
import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart' as adk;
import 'package:adk_litertlm/adk_litertlm.dart';
import 'package:adk_litertlm/src/active_litert_conversation.dart';
import 'package:litertlm_dart/litertlm_dart.dart' as litert;
import 'package:test/test.dart';

void main() {
  group('LiteRtLmModel Tests', () {
    late FakeEngineClient fakeEngine;

    setUp(() {
      fakeEngine = FakeEngineClient();
    });

    test('generateContent stream = false returns response and disposes', () async {
      final model = LiteRtLmModel.fromClient(fakeEngine, model: 'test-model');

      final request = adk.LlmRequest(
        contents: [adk.Content.userText('Hello')],
      );

      final fakeConv = FakeConversationClient();
      fakeConv.sendMessageHandler = (msg) {
        return litert.Message.model('Expected response text');
      };
      fakeEngine.nextConversation = fakeConv;

      final responses = await model.generateContent(request, stream: false).toList();

      expect(responses.length, equals(1));
      expect(responses[0].content?.parts[0].text, equals('Expected response text'));
      expect(fakeConv.closeCallCount, equals(0));

      await model.close();
      expect(fakeConv.closeCallCount, equals(1));
    });

    test('generateContent stream = true emits streaming responses and thought channel', () async {
      final model = LiteRtLmModel.fromClient(fakeEngine, model: 'test-model');

      final request = adk.LlmRequest(
        contents: [adk.Content.userText('Hi')],
      );

      final fakeConv = FakeConversationClient();
      fakeConv.sendMessageStreamHandler = (msg) {
        return Stream.fromIterable([
          litert.Message(
            role: litert.Role.model,
            channels: const {'thought': 'Thinking...'},
          ),
          litert.Message.model('Hello'),
          litert.Message.model(' world'),
        ]);
      };
      fakeEngine.nextConversation = fakeConv;

      final responses = await model.generateContent(request, stream: true).toList();

      expect(responses.length, equals(4));
      expect(responses[0].content?.parts[0].thought, isTrue);
      expect(responses[0].content?.parts[0].text, equals('Thinking...'));
      expect(responses[0].partial, isTrue);

      expect(responses[1].content?.parts[0].text, equals('Hello'));
      expect(responses[1].partial, isTrue);

      expect(responses[2].content?.parts[0].text, equals(' world'));
      expect(responses[2].partial, isTrue);

      final finalParts = responses[3].content!.parts;
      expect(finalParts[0].thought, isTrue);
      expect(finalParts[0].text, equals('Thinking...'));
      expect(finalParts[1].thought, isFalse);
      expect(finalParts[1].text, equals('Hello world'));
      expect(responses[3].partial, isFalse);

      await model.close();
      expect(fakeConv.closeCallCount, equals(1));
    });

    test('generateContent reuses conversation on cache hit', () async {
      final model = LiteRtLmModel.fromClient(fakeEngine, model: 'test-model');

      final fakeConv = FakeConversationClient();
      var sendCount = 0;
      fakeConv.sendMessageHandler = (msg) {
        sendCount++;
        return litert.Message.model('Response $sendCount');
      };
      fakeEngine.nextConversation = fakeConv;

      // Turn 1
      final request1 = adk.LlmRequest(
        contents: [adk.Content.userText('Turn 1 request')],
      );
      final responses1 = await model.generateContent(request1, stream: false).toList();
      expect(responses1[0].content?.parts[0].text, equals('Response 1'));

      // Turn 2 (cache hit)
      final request2 = adk.LlmRequest(
        contents: [
          adk.Content.userText('Turn 1 request'),
          adk.Content.modelText('Response 1'),
          adk.Content.userText('Turn 2 request'),
        ],
      );
      final responses2 = await model.generateContent(request2, stream: false).toList();
      expect(responses2[0].content?.parts[0].text, equals('Response 2'));

      expect(fakeEngine.createConversationCallCount, equals(1));
      expect(fakeConv.sendMessageCallCount, equals(2));

      await model.close();
      expect(fakeConv.closeCallCount, equals(1));
    });

    test('generateContent closes and recreates conversation on cache miss', () async {
      final model = LiteRtLmModel.fromClient(fakeEngine, model: 'test-model');

      final fakeConv1 = FakeConversationClient();
      fakeConv1.sendMessageHandler = (msg) => litert.Message.model('Response 1');

      final fakeConv2 = FakeConversationClient();
      fakeConv2.sendMessageHandler = (msg) => litert.Message.model('Response 2');

      fakeEngine.conversationsToReturn = [fakeConv1, fakeConv2];

      // Turn 1
      final request1 = adk.LlmRequest(
        contents: [adk.Content.userText('Turn 1 request')],
      );
      final responses1 = await model.generateContent(request1, stream: false).toList();
      expect(responses1[0].content?.parts[0].text, equals('Response 1'));

      // Turn 2 (cache miss - different turn 1 request)
      final request2 = adk.LlmRequest(
        contents: [
          adk.Content.userText('Different turn 1 request'),
          adk.Content.modelText('Response 1'),
          adk.Content.userText('Turn 2 request'),
        ],
      );
      final responses2 = await model.generateContent(request2, stream: false).toList();
      expect(responses2[0].content?.parts[0].text, equals('Response 2'));

      expect(fakeEngine.createConversationCallCount, equals(2));
      expect(fakeConv1.closeCallCount, equals(1));
      expect(fakeConv2.closeCallCount, equals(0));

      await model.close();
      expect(fakeConv2.closeCallCount, equals(1));
    });

    test('generateContent with function response part maps to TOOL role with id', () async {
      final model = LiteRtLmModel.fromClient(fakeEngine, model: 'test-model');

      final fakeConv = FakeConversationClient();
      litert.Message? lastSentMessage;
      fakeConv.sendMessageHandler = (msg) {
        lastSentMessage = msg;
        return litert.Message.model('Response text');
      };
      fakeEngine.nextConversation = fakeConv;

      final request = adk.LlmRequest(
        contents: [
          adk.Content(
            role: 'user',
            parts: [
              adk.Part(
                functionResponse: adk.FunctionResponse(
                  name: 'test_func',
                  response: {'result': 'success'},
                  id: 'call_42',
                ),
              ),
            ],
          ),
        ],
      );

      await model.generateContent(request, stream: false).toList();

      expect(lastSentMessage, isNotNull);
      expect(lastSentMessage!.role, equals(litert.Role.tool));
      final litert.ToolResponseContent tr =
          lastSentMessage!.contents.single as litert.ToolResponseContent;
      expect(tr.name, equals('test_func'));
      expect(tr.id, equals('call_42'));

      await model.close();
    });

    test('generateContent error handling in unary and stream modes', () async {
      final model = LiteRtLmModel.fromClient(
        fakeEngine,
        ownsEngine: true,
        model: 'test-model',
      );

      // Empty contents error
      final emptyReq = adk.LlmRequest(contents: []);
      final emptyRes = await model.generateContent(emptyReq, stream: false).toList();
      expect(emptyRes.first.errorMessage, contains('Empty request contents'));

      final emptyStreamRes = await model.generateContent(emptyReq, stream: true).toList();
      expect(emptyStreamRes.first.errorMessage, contains('Empty request contents'));

      // Stream error during sendMessageStream
      final fakeConv = FakeConversationClient();
      fakeConv.sendMessageStreamHandler = (msg) {
        throw StateError('Stream failure');
      };
      fakeEngine.nextConversation = fakeConv;

      final req = adk.LlmRequest(contents: [adk.Content.userText('Hello')]);
      final streamErrors = await model.generateContent(req, stream: true).toList();
      expect(streamErrors.first.errorMessage, contains('Stream failure'));

      // Unary error during sendMessage
      final fakeConvUnary = FakeConversationClient();
      fakeConvUnary.sendMessageHandler = (msg) {
        throw StateError('Unary failure');
      };
      fakeEngine.nextConversation = fakeConvUnary;
      final unaryErrors = await model.generateContent(req, stream: false).toList();
      expect(unaryErrors.first.errorMessage, contains('Unary failure'));

      await model.dispose();
      expect(fakeEngine.closeCallCount, equals(1));
    });

    test('tools, systemInstruction, samplerConfig, and maxOutputTokens mapping', () async {
      final model = LiteRtLmModel.fromClient(fakeEngine, model: 'test-model');
      final fakeConv = FakeConversationClient();
      fakeEngine.nextConversation = fakeConv;

      final toolDecl = adk.ToolDeclaration(
        functionDeclarations: [
          adk.FunctionDeclaration(
            name: 'calc',
            description: 'Calculator',
            parameters: {'type': 'object'},
          ),
        ],
      );

      final req = adk.LlmRequest(
        contents: [adk.Content.userText('Calculate 2+2')],
        config: adk.GenerateContentConfig(
          systemInstruction: 'Be helpful.',
          tools: [toolDecl],
          temperature: 0.25,
          topK: 20,
          topP: 0.9,
          maxOutputTokens: 256,
        ),
      );

      await model.generateContent(req, stream: false).toList();
      expect(fakeEngine.lastConfig?.tools.length, equals(1));
      expect(fakeEngine.lastConfig?.tools.first.name, equals('calc'));
      expect(fakeEngine.lastConfig?.tools.first.execute, isNull);
      expect(fakeEngine.lastConfig?.systemInstruction, equals('Be helpful.'));
      expect(fakeEngine.lastConfig?.maxOutputTokens, equals(256));
      expect(fakeEngine.lastConfig?.samplerConfig?.temperature, equals(0.25));
      expect(fakeEngine.lastConfig?.samplerConfig?.topK, equals(20));
      expect(fakeEngine.lastConfig?.samplerConfig?.topP, equals(0.9));
      expect(fakeEngine.lastConfig?.automaticToolCalling, isFalse);

      await model.close();
    });

    test('message mapping across roles, tool calls, and multimodal parts', () async {
      final model = LiteRtLmModel.fromClient(fakeEngine, model: 'test-model');
      final fakeConv = FakeConversationClient();
      fakeEngine.nextConversation = fakeConv;

      final req = adk.LlmRequest(
        contents: [
          adk.Content(role: 'system', parts: [adk.Part.text('Sys')]),
          adk.Content(role: 'tool', parts: [adk.Part.text('Tool output')]),
          adk.Content(
            role: 'model',
            parts: [
              adk.Part(
                functionCall: adk.FunctionCall(
                  name: 'search',
                  args: {'q': 'dart'},
                  id: 'fc_1',
                ),
              ),
            ],
          ),
          adk.Content(
            role: 'user',
            parts: [
              adk.Part(
                inlineData: adk.InlineData(mimeType: 'image/png', data: [1, 2, 3]),
              ),
              adk.Part(
                inlineData: adk.InlineData(mimeType: 'audio/wav', data: [4, 5, 6]),
              ),
              adk.Part(
                fileData: adk.FileData(mimeType: 'image/jpeg', fileUri: '/tmp/pic.jpg'),
              ),
              adk.Part(
                fileData: adk.FileData(mimeType: 'audio/mp3', fileUri: '/tmp/sound.mp3'),
              ),
              adk.Part(
                functionResponse: adk.FunctionResponse(name: 'fn', response: {'ok': true}),
              ),
            ],
          ),
          adk.Content(role: 'custom', parts: [adk.Part.text('Fallback to user')]),
        ],
      );

      fakeConv.sendMessageStreamHandler = (msg) {
        return Stream.value(
          litert.Message(
            role: litert.Role.model,
            contents: [
              const litert.TextContent('Result: '),
              litert.ImageBytesContent(Uint8List.fromList([1])),
              const litert.ImageFileContent('/img.png'),
              litert.AudioBytesContent(Uint8List.fromList([2])),
              const litert.AudioFileContent('/audio.wav'),
              const litert.ToolResponseContent('fn', {'res': 1}),
            ],
            toolCalls: [
              litert.ToolCall('done', const {'status': 200}, id: 'tc_99'),
            ],
          ),
        );
      };

      final responses = await model.generateContent(req, stream: true).toList();
      expect(responses.length, equals(2));
      final finalRes = responses.last;
      final fcPart = finalRes.content?.parts.firstWhere(
        (p) => p.functionCall?.name == 'done',
      );
      expect(fcPart?.functionCall?.id, equals('tc_99'));

      await model.close();
    });

    test('active conversation equality matching branches', () {
      final active = ActiveLiteRtLmConversation();
      final fakeConv = FakeConversationClient();

      final c1 = [
        adk.Content(
          role: 'user',
          parts: [
            adk.Part(
              functionCall: adk.FunctionCall(name: 'f1', args: {'a': 1}),
            ),
            adk.Part(
              functionResponse: adk.FunctionResponse(name: 'r1', response: {'b': 2}),
            ),
            adk.Part(
              inlineData: adk.InlineData(mimeType: 'image/png', data: [1, 2]),
            ),
            adk.Part(
              fileData: adk.FileData(mimeType: 'image/jpeg', fileUri: 'file://img'),
            ),
          ],
        ),
      ];

      active.update(fakeConv, c1);
      expect(active.matches(c1), isTrue);

      // Different function call
      final cDiffFc = [
        adk.Content(
          role: 'user',
          parts: [
            adk.Part(functionCall: adk.FunctionCall(name: 'f2', args: {'a': 1})),
            adk.Part(functionResponse: adk.FunctionResponse(name: 'r1', response: {'b': 2})),
            adk.Part(inlineData: adk.InlineData(mimeType: 'image/png', data: [1, 2])),
            adk.Part(fileData: adk.FileData(mimeType: 'image/jpeg', fileUri: 'file://img')),
          ],
        ),
      ];
      expect(active.matches(cDiffFc), isFalse);

      // Different function response
      final cDiffFr = [
        adk.Content(
          role: 'user',
          parts: [
            adk.Part(functionCall: adk.FunctionCall(name: 'f1', args: {'a': 1})),
            adk.Part(functionResponse: adk.FunctionResponse(name: 'r2', response: {'b': 2})),
            adk.Part(inlineData: adk.InlineData(mimeType: 'image/png', data: [1, 2])),
            adk.Part(fileData: adk.FileData(mimeType: 'image/jpeg', fileUri: 'file://img')),
          ],
        ),
      ];
      expect(active.matches(cDiffFr), isFalse);

      // Different inline data
      final cDiffId = [
        adk.Content(
          role: 'user',
          parts: [
            adk.Part(functionCall: adk.FunctionCall(name: 'f1', args: {'a': 1})),
            adk.Part(functionResponse: adk.FunctionResponse(name: 'r1', response: {'b': 2})),
            adk.Part(inlineData: adk.InlineData(mimeType: 'audio/wav', data: [1, 2])),
            adk.Part(fileData: adk.FileData(mimeType: 'image/jpeg', fileUri: 'file://img')),
          ],
        ),
      ];
      expect(active.matches(cDiffId), isFalse);

      // Different file data
      final cDiffFd = [
        adk.Content(
          role: 'user',
          parts: [
            adk.Part(functionCall: adk.FunctionCall(name: 'f1', args: {'a': 1})),
            adk.Part(functionResponse: adk.FunctionResponse(name: 'r1', response: {'b': 2})),
            adk.Part(inlineData: adk.InlineData(mimeType: 'image/png', data: [1, 2])),
            adk.Part(fileData: adk.FileData(mimeType: 'image/png', fileUri: 'file://other')),
          ],
        ),
      ];
      expect(active.matches(cDiffFd), isFalse);

      // Different thought
      final cDiffThought = [
        adk.Content(
          role: 'user',
          parts: [
            adk.Part(text: 'think', thought: true),
          ],
        ),
      ];
      final cNoThought = [
        adk.Content(
          role: 'user',
          parts: [
            adk.Part(text: 'think', thought: false),
          ],
        ),
      ];
      active.update(fakeConv, cDiffThought);
      expect(active.matches(cNoThought), isFalse);
    });
  });
}

class FakeEngineClient implements LiteRtLmEngineClient {
  int createConversationCallCount = 0;
  int closeCallCount = 0;
  litert.ConversationConfig? lastConfig;

  FakeConversationClient? nextConversation;
  List<FakeConversationClient> conversationsToReturn = [];

  @override
  Future<LiteRtLmConversationClient> createConversation([
    litert.ConversationConfig? config,
  ]) async {
    createConversationCallCount += 1;
    lastConfig = config;
    if (conversationsToReturn.isNotEmpty) {
      return conversationsToReturn.removeAt(0);
    }
    return nextConversation ?? FakeConversationClient();
  }

  @override
  Future<void> close() async {
    closeCallCount += 1;
  }
}

class FakeConversationClient implements LiteRtLmConversationClient {
  int sendMessageCallCount = 0;
  litert.Message? lastMessageSent;
  litert.Message Function(litert.Message)? sendMessageHandler;
  Stream<litert.Message> Function(litert.Message)? sendMessageStreamHandler;
  int closeCallCount = 0;

  @override
  Future<litert.Message> sendMessage(litert.Message message) async {
    sendMessageCallCount += 1;
    lastMessageSent = message;
    if (sendMessageHandler != null) {
      return sendMessageHandler!(message);
    }
    return litert.Message(role: litert.Role.model);
  }

  @override
  Stream<litert.Message> sendMessageStream(litert.Message message) {
    sendMessageCallCount += 1;
    lastMessageSent = message;
    if (sendMessageStreamHandler != null) {
      return sendMessageStreamHandler!(message);
    }
    return Stream.value(litert.Message(role: litert.Role.model));
  }

  @override
  Future<void> close() async {
    closeCallCount += 1;
  }
}
