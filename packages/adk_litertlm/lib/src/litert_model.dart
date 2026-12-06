/// On-device LiteRT-LM `BaseLlm` adapter implementation.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart' as adk;
import 'package:litertlm_dart/litertlm_dart.dart' as litert;

import 'active_litert_conversation.dart';
import 'litert_client.dart';

/// A [adk.BaseLlm] implementation that uses the pure-Dart `litertlm_dart`
/// runtime to generate content on-device.
///
/// ```dart
/// final model = LiteRtLmModel.fromConfig(
///   litert.EngineConfig(modelPath: '/path/to/model.litertlm'),
///   model: 'gemma-4-e2b',
/// );
/// final agent = adk.LlmAgent(
///   name: 'on_device_agent',
///   model: model,
///   instruction: 'Answer questions concisely.',
/// );
/// await model.close();
/// ```
class LiteRtLmModel extends adk.BaseLlm {
  /// Creates a [LiteRtLmModel] instance wrapping a pre-created [litert.Engine].
  LiteRtLmModel(
    litert.Engine engine, {
    bool ownsEngine = false,
    required String model,
  }) : this.fromClient(
         DartLiteRtLmEngineClient(engine),
         ownsEngine: ownsEngine,
         model: model,
       );

  /// Creates a [LiteRtLmModel] instance that lazily creates and owns a
  /// [litert.Engine] from [config].
  factory LiteRtLmModel.fromConfig(
    litert.EngineConfig config, {
    required String model,
  }) {
    return LiteRtLmModel.fromClient(
      DartLiteRtLmEngineClient.fromConfig(config),
      ownsEngine: true,
      model: model,
    );
  }

  /// Creates a [LiteRtLmModel] backed by a custom [LiteRtLmEngineClient].
  LiteRtLmModel.fromClient(
    this.client, {
    this.ownsEngine = false,
    required super.model,
  });

  /// The underlying LiteRT-LM engine client.
  final LiteRtLmEngineClient client;

  /// Whether this model owns [client] and should close it on [close].
  final bool ownsEngine;

  final ActiveLiteRtLmConversation _activeConversation =
      ActiveLiteRtLmConversation();

  @override
  Stream<adk.LlmResponse> generateContent(
    adk.LlmRequest request, {
    bool stream = false,
  }) async* {
    if (stream) {
      LiteRtLmConversationClient conversation;
      litert.Message lastMessage;
      try {
        final pair = await _getOrCreateConversation(request);
        conversation = pair.$1;
        lastMessage = pair.$2;
      } catch (e) {
        yield adk.LlmResponse(errorMessage: e.toString());
        return;
      }

      final accumulatedText = StringBuffer();
      final accumulatedThought = StringBuffer();
      adk.LlmResponse? lastResponse;
      var isCompleted = false;

      try {
        await for (final msgChunk in conversation.sendMessageStream(
          lastMessage,
        )) {
          final response = _mapMessageToLlmResponse(msgChunk, partial: true);
          if (response.content != null) {
            for (final part in response.content!.parts) {
              if (part.text != null) {
                if (part.thought) {
                  accumulatedThought.write(part.text!);
                } else {
                  accumulatedText.write(part.text!);
                }
              }
            }
          }
          lastResponse = response;
          yield response;
        }

        final finalParts = <adk.Part>[];
        if (accumulatedThought.isNotEmpty) {
          finalParts.add(
            adk.Part.text(accumulatedThought.toString(), thought: true),
          );
        }
        if (accumulatedText.isNotEmpty) {
          finalParts.add(adk.Part.text(accumulatedText.toString()));
        }
        if (lastResponse?.content != null) {
          for (final part in lastResponse!.content!.parts) {
            if (part.functionCall != null) {
              finalParts.add(part);
            }
          }
        }

        final finalResponse = adk.LlmResponse(
          content: adk.Content(role: 'model', parts: finalParts),
          partial: false,
        );

        if (finalResponse.content != null) {
          _activeConversation.update(conversation, [
            ...request.contents,
            finalResponse.content!,
          ]);
        }

        yield finalResponse;
        isCompleted = true;
      } catch (e) {
        await _activeConversation.clear();
        yield adk.LlmResponse(errorMessage: e.toString());
      } finally {
        if (!isCompleted) {
          await _activeConversation.clear();
        }
      }
    } else {
      LiteRtLmConversationClient conversation;
      litert.Message lastMessage;
      try {
        final pair = await _getOrCreateConversation(request);
        conversation = pair.$1;
        lastMessage = pair.$2;
      } catch (e) {
        yield adk.LlmResponse(errorMessage: e.toString());
        return;
      }

      try {
        final responseMessage = await conversation.sendMessage(lastMessage);
        final response = _mapMessageToLlmResponse(
          responseMessage,
          partial: false,
        );
        if (response.content != null) {
          _activeConversation.update(conversation, [
            ...request.contents,
            response.content!,
          ]);
        }
        yield response;
      } catch (e) {
        await _activeConversation.clear();
        yield adk.LlmResponse(errorMessage: e.toString());
      }
    }
  }

  Future<(LiteRtLmConversationClient, litert.Message)> _getOrCreateConversation(
    adk.LlmRequest request,
  ) async {
    if (request.contents.isEmpty) {
      throw ArgumentError('Empty request contents');
    }

    final history = request.contents.sublist(0, request.contents.length - 1);
    final lastMessage = request.contents.last;
    final liteRtLmLastMessage = _mapContentToMessage(lastMessage);

    LiteRtLmConversationClient conversation;
    if (_activeConversation.matches(history)) {
      conversation = _activeConversation.conversation!;
    } else {
      await _activeConversation.clear();

      final tools = <litert.Tool>[];
      final reqTools = request.config.tools;
      if (reqTools != null) {
        for (final toolDecl in reqTools) {
          for (final decl in toolDecl.functionDeclarations) {
            tools.add(
              litert.Tool(
                name: decl.name,
                description: decl.description,
                parameters: decl.parameters,
              ),
            );
          }
        }
      }

      final systemInstStr = request.config.systemInstruction;
      final String? systemInstruction =
          (systemInstStr != null && systemInstStr.isNotEmpty)
          ? systemInstStr
          : null;

      final initialMessages = history.map(_mapContentToMessage).toList();

      litert.SamplerConfig? samplerConfig;
      final adk.GenerateContentConfig cfg = request.config;
      if (cfg.temperature != null || cfg.topK != null || cfg.topP != null) {
        samplerConfig = litert.SamplerConfig(
          topK: cfg.topK ?? 40,
          topP: cfg.topP ?? 0.95,
          temperature: cfg.temperature ?? 0.8,
        );
      }

      final conversationConfig = litert.ConversationConfig(
        systemInstruction: systemInstruction,
        initialMessages: initialMessages,
        tools: tools,
        samplerConfig: samplerConfig,
        maxOutputTokens: cfg.maxOutputTokens,
        automaticToolCalling: false,
      );

      conversation = await client.createConversation(conversationConfig);
      _activeConversation.update(conversation, history);
    }

    return (conversation, liteRtLmLastMessage);
  }

  /// Releases resources used by the model and its engine client.
  Future<void> close() async {
    await _activeConversation.clear();
    if (ownsEngine) {
      await client.close();
    }
  }

  /// Releases resources (alias for [close] compatibility).
  Future<void> dispose() => close();
}

// --- Mapping Helpers ---

litert.Message _mapContentToMessage(adk.Content adkContent) {
  final isToolResponse = adkContent.parts.any(
    (part) => part.functionResponse != null,
  );
  final role = isToolResponse
      ? litert.Role.tool
      : switch (adkContent.role) {
          'user' => litert.Role.user,
          'model' => litert.Role.model,
          'system' => litert.Role.system,
          'tool' => litert.Role.tool,
          _ => litert.Role.user,
        };

  final parts = adkContent.parts
      .map(_mapPartToContent)
      .whereType<litert.Content>()
      .toList();

  final toolCalls = role == litert.Role.model
      ? adkContent.parts
            .map((part) {
              final fc = part.functionCall;
              if (fc != null) {
                return litert.ToolCall(fc.name, fc.args, id: fc.id);
              }
              return null;
            })
            .whereType<litert.ToolCall>()
            .toList()
      : const <litert.ToolCall>[];

  return litert.Message(
    role: role,
    contents: parts,
    toolCalls: toolCalls,
  );
}

litert.Content? _mapPartToContent(adk.Part part) {
  final text = part.text;
  final inlineData = part.inlineData;
  final fileData = part.fileData;
  final functionResponse = part.functionResponse;

  if (text != null) {
    return litert.Content.text(text);
  }
  if (inlineData != null) {
    final mimeType = inlineData.mimeType.toLowerCase();
    final data = Uint8List.fromList(inlineData.data);
    if (mimeType.startsWith('image/')) {
      return litert.Content.imageBytes(data);
    } else if (mimeType.startsWith('audio/')) {
      return litert.Content.audioBytes(data);
    }
  }
  if (fileData != null) {
    final mimeType = fileData.mimeType?.toLowerCase() ?? '';
    final path = fileData.fileUri;
    if (mimeType.startsWith('image/')) {
      return litert.Content.imageFile(path);
    } else if (mimeType.startsWith('audio/')) {
      return litert.Content.audioFile(path);
    }
  }
  if (functionResponse != null) {
    return litert.Content.toolResponse(
      functionResponse.name,
      functionResponse.response,
      id: functionResponse.id,
    );
  }
  return null;
}

adk.LlmResponse _mapMessageToLlmResponse(
  litert.Message message, {
  bool partial = false,
}) {
  final adkParts = <adk.Part>[];
  final String? thought = message.channels['thought'];
  if (thought != null && thought.isNotEmpty) {
    adkParts.add(adk.Part.text(thought, thought: true));
  }

  for (final content in message.contents) {
    switch (content) {
      case litert.TextContent(:final text):
        adkParts.add(adk.Part.text(text));
      case litert.ImageBytesContent():
        adkParts.add(adk.Part.text('[Image Bytes]'));
      case litert.ImageFileContent(:final path):
        adkParts.add(adk.Part.text('[Image File: $path]'));
      case litert.AudioBytesContent():
        adkParts.add(adk.Part.text('[Audio Bytes]'));
      case litert.AudioFileContent(:final path):
        adkParts.add(adk.Part.text('[Audio File: $path]'));
      case litert.ToolResponseContent(:final name):
        adkParts.add(adk.Part.text('[Tool Response: $name]'));
    }
  }

  for (final toolCall in message.toolCalls) {
    adkParts.add(
      adk.Part(
        functionCall: adk.FunctionCall(
          name: toolCall.name,
          args: toolCall.arguments,
          id: toolCall.id,
        ),
      ),
    );
  }

  return adk.LlmResponse(
    content: adk.Content(role: 'model', parts: adkParts),
    partial: partial,
  );
}
