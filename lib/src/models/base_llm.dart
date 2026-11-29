/// Base model adapter contract for ADK language model integrations.
library;

import 'dart:async';

import '../types/content.dart';
import 'base_llm_connection.dart';
import 'capabilities.dart';
import 'llm_request.dart';
import 'llm_response.dart';

/// Base interface for model adapters used by the runner.
abstract class BaseLlm {
  /// Creates an LLM adapter bound to [model].
  BaseLlm({required this.model});

  /// The model identifier sent to the backend.
  String model;

  /// Self-reported capabilities snapshot for this LLM instance.
  LlmCapabilities get capabilities => LlmCapabilities.defaultCapabilities;

  /// Whether tool dynamic instructions can be routed into request `contents`
  /// instead of `systemInstruction`.
  bool get supportsDynamicInstructionRouting => true;

  /// Generates model responses for [request].
  ///
  /// When [stream] is true, implementations may emit partial responses.
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  });

  /// Creates a live connection to the LLM.
  FutureOr<BaseLlmConnection> connect(LlmRequest request) {
    throw UnimplementedError('Live connection is not supported for $model.');
  }

  /// Appends a fallback user turn when [request] has no trailing user content.
  void maybeAppendUserContent(LlmRequest request) {
    final Content? lastContent = lastNonTransientContent(request);
    if (lastContent == null) {
      request.contents.add(
        Content.userText(
          'Handle the requests as specified in the System Instruction.',
        ),
      );
      return;
    }

    if (lastContent.role != 'user' || request.contents.last.role != 'user') {
      request.contents.add(
        Content.userText(
          'Continue processing previous requests as instructed. Exit or provide a summary if no more outputs are needed.',
        ),
      );
    }
  }
}
