/// Gemini live-session connection adapters and event models.
library;

import 'dart:async';
import 'dart:developer' as developer;

import '../types/content.dart';
import '../utils/content_utils.dart';
import '../utils/model_name_utils.dart';
import '../utils/variant_utils.dart';
import 'base_llm.dart';
import 'base_llm_connection.dart';
import 'llm_request.dart';
import 'llm_response.dart';

export '../utils/content_utils.dart' show filterMediaHistory;
export '_gemini_live_ws.dart'
    show GeminiWebSocketChannel, GeminiWebSocketConnector;
export 'gemini_live_websocket_session.dart' show GeminiWebSocketLiveSession;

/// Transcription delta emitted by Gemini live sessions.
class GeminiTranscriptionEvent {
  /// Creates a transcription event.
  GeminiTranscriptionEvent({this.text, this.finished = false});

  /// Partial transcription text.
  final String? text;

  /// Whether this transcription segment is finalized.
  final bool finished;
}

/// Usage metadata payload emitted by Gemini live sessions.
class GeminiUsageMetadata {
  /// Creates usage metadata.
  GeminiUsageMetadata({
    this.promptTokenCount,
    this.initialPromptTokenCount,
    this.cachedContentTokenCount,
    this.candidatesTokenCount,
    this.totalTokenCount,
    this.thoughtsTokenCount,
    this.toolUsePromptTokenCount,
    this.promptTokensDetails,
    this.cacheTokensDetails,
    this.candidatesTokensDetails,
    this.toolUsePromptTokensDetails,
    this.trafficType,
  });

  /// Number of input tokens consumed.
  final int? promptTokenCount;

  /// Number of input tokens consumed in the initial hop of a multi-hop call.
  final int? initialPromptTokenCount;

  /// Number of cached input tokens reused.
  final int? cachedContentTokenCount;

  /// Number of output tokens produced.
  final int? candidatesTokenCount;

  /// Total number of tokens consumed.
  final int? totalTokenCount;

  /// Number of thinking/reasoning tokens consumed.
  final int? thoughtsTokenCount;

  /// Number of tool-use prompt tokens consumed.
  final int? toolUsePromptTokenCount;

  /// Detailed breakdown of prompt tokens.
  final Object? promptTokensDetails;

  /// Detailed breakdown of cached tokens.
  final Object? cacheTokensDetails;

  /// Detailed breakdown of candidate tokens.
  final Object? candidatesTokensDetails;

  /// Detailed breakdown of tool-use prompt tokens.
  final Object? toolUsePromptTokensDetails;

  /// Traffic type reported by the backend.
  final String? trafficType;

  /// Converts usage metadata to a JSON-compatible map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (promptTokenCount != null) 'prompt_token_count': promptTokenCount,
      if (initialPromptTokenCount != null)
        'initial_prompt_token_count': initialPromptTokenCount,
      if (cachedContentTokenCount != null)
        'cached_content_token_count': cachedContentTokenCount,
      if (candidatesTokenCount != null)
        'candidates_token_count': candidatesTokenCount,
      if (totalTokenCount != null) 'total_token_count': totalTokenCount,
      if (thoughtsTokenCount != null)
        'thoughts_token_count': thoughtsTokenCount,
      if (toolUsePromptTokenCount != null)
        'tool_use_prompt_token_count': toolUsePromptTokenCount,
      if (promptTokensDetails != null)
        'prompt_tokens_details': promptTokensDetails,
      if (cacheTokensDetails != null)
        'cache_tokens_details': cacheTokensDetails,
      if (candidatesTokensDetails != null)
        'candidates_tokens_details': candidatesTokensDetails,
      if (toolUsePromptTokensDetails != null)
        'tool_use_prompt_tokens_details': toolUsePromptTokensDetails,
      if (trafficType != null) 'traffic_type': trafficType,
    };
  }
}

/// Tool-call payload emitted by Gemini live sessions.
class GeminiToolCallPayload {
  /// Creates a tool-call payload.
  GeminiToolCallPayload({List<FunctionCall>? functionCalls})
    : functionCalls = functionCalls ?? <FunctionCall>[];

  /// Function calls requested by the model.
  final List<FunctionCall> functionCalls;
}

/// Tool-call cancellation payload emitted by Gemini live sessions.
class GeminiToolCallCancellationPayload {
  /// Creates a tool-call cancellation payload.
  GeminiToolCallCancellationPayload({List<String>? ids})
    : ids = ids ?? <String>[];

  /// Identifiers of cancelled tool calls.
  final List<String> ids;
}

/// Server-content payload emitted by Gemini live sessions.
class GeminiServerContentPayload {
  /// Creates a server-content payload.
  GeminiServerContentPayload({
    this.modelTurn,
    this.groundingMetadata,
    this.interrupted = false,
    this.turnComplete = false,
    this.generationComplete = false,
    this.turnCompleteReason,
    this.interactionStatus,
    this.inputTranscription,
    this.outputTranscription,
  });

  /// Model turn content emitted by the server.
  final Content? modelTurn;

  /// Provider grounding metadata associated with this server payload.
  final Object? groundingMetadata;

  /// Whether generation was interrupted.
  final bool interrupted;

  /// Whether the model turn has completed.
  final bool turnComplete;

  /// Whether generation has completed at the server level.
  final bool generationComplete;

  /// Reason why the turn completed.
  final String? turnCompleteReason;

  /// Live session interaction status (`IN_PROGRESS` or `IDLE`).
  final String? interactionStatus;

  /// Input-side transcription event.
  final GeminiTranscriptionEvent? inputTranscription;

  /// Output-side transcription event.
  final GeminiTranscriptionEvent? outputTranscription;
}

/// Message envelope emitted by Gemini live sessions.
class GeminiLiveSessionMessage {
  /// Creates a live-session message.
  GeminiLiveSessionMessage({
    this.usageMetadata,
    this.serverContent,
    this.toolCall,
    this.toolCallCancellation,
    this.sessionResumptionUpdate,
    this.goAway,
    this.voiceActivity,
  });

  /// Usage metadata update, when available.
  final GeminiUsageMetadata? usageMetadata;

  /// Server-generated content payload, when available.
  final GeminiServerContentPayload? serverContent;

  /// Tool-call payload, when available.
  final GeminiToolCallPayload? toolCall;

  /// Tool-call cancellation payload, when available.
  final GeminiToolCallCancellationPayload? toolCallCancellation;

  /// Session resumption metadata update, when available.
  final Object? sessionResumptionUpdate;

  /// Go-away control payload requesting client reconnection.
  final Object? goAway;

  /// Voice activity event payload, when available.
  final VoiceActivity? voiceActivity;
}

/// Runtime contract for Gemini live session transports.
abstract class GeminiLiveSession {
  /// Provider live session identifier, when available.
  String? get liveSessionId => null;

  /// Sends conversation [turns] to the live session.
  Future<void> sendContent({
    required List<Content> turns,
    required bool turnComplete,
  });

  /// Sends tool response payloads back to the live session.
  Future<void> sendToolResponses({
    required List<FunctionResponse> functionResponses,
  });

  /// Sends realtime binary input [blob] to the live session.
  Future<void> sendRealtimeInput({required RealtimeBlob blob});

  /// Sends realtime audio [blob] for Gemini 3.x live sessions.
  Future<void> sendRealtimeAudio({required RealtimeBlob blob}) =>
      sendRealtimeInput(blob: blob);

  /// Sends realtime video/image [blob] for Gemini 3.x live sessions.
  Future<void> sendRealtimeVideo({required RealtimeBlob blob}) =>
      sendRealtimeInput(blob: blob);

  /// Signals the start of user speech activity when manual VAD is enabled.
  Future<void> sendActivityStart() async {}

  /// Signals the end of user speech activity when manual VAD is enabled.
  Future<void> sendActivityEnd() async {}

  /// Replaces the system instruction or tools on the open live session.
  Future<void> sendContextUpdate({
    Content? systemInstruction,
    List<ToolDeclaration>? tools,
  }) async {}

  /// Receives live-session messages from the transport.
  Stream<GeminiLiveSessionMessage> receive();

  /// Closes the underlying live session.
  Future<void> close();
}

/// [BaseLlmConnection] implementation backed by Gemini live/fallback flows.
class GeminiLlmConnection extends BaseLlmConnection {
  /// Creates a Gemini LLM connection.
  GeminiLlmConnection({
    required BaseLlm model,
    LlmRequest? initialRequest,
    GeminiLiveSession? liveSession,
    GoogleLLMVariant apiBackend = GoogleLLMVariant.vertexAi,
    String? modelVersion,
  }) : _model = model,
       _initialRequest =
           initialRequest?.sanitizedForModelCall() ?? LlmRequest(),
       _liveSession = liveSession,
       _apiBackend = apiBackend,
       _modelVersion = modelVersion;

  final BaseLlm _model;
  final LlmRequest _initialRequest;
  final GeminiLiveSession? _liveSession;
  final GoogleLLMVariant _apiBackend;
  final String? _modelVersion;
  final StreamController<LlmResponse> _responses =
      StreamController<LlmResponse>.broadcast();

  final List<Content> _history = <Content>[];
  StreamSubscription<GeminiLiveSessionMessage>? _liveSubscription;
  String _inputTranscriptionText = '';
  String _outputTranscriptionText = '';
  String _textBuffer = '';
  bool _isThoughtBuffer = false;
  Object? _lastGroundingMetadata;
  Future<void> _lastDispatch = Future<void>.value();
  bool _closed = false;

  /// Configured Google backend variant for this connection.
  GoogleLLMVariant get apiBackend => _apiBackend;

  @override
  Future<void> sendHistory(List<Content> history) async {
    if (_closed) {
      return;
    }

    if (_liveSession != null) {
      final GeminiLiveSession liveSession = _liveSession;
      final List<Content> filtered = filterMediaHistory(history);
      if (filtered.isEmpty) {
        return;
      }
      await liveSession.sendContent(
        turns: filtered,
        turnComplete: filtered.last.role == 'user',
      );
      await _ensureLiveReceiveLoop();
      return;
    }

    _history
      ..clear()
      ..addAll(history.map((Content content) => content.copyWith()));
    final Content? last = _history.isEmpty ? null : _history.last;
    if (last != null && last.role == 'user') {
      await _dispatchFallback();
    }
  }

  @override
  Future<void> sendContent(Content content, {bool partial = false}) async {
    if (_closed) {
      return;
    }

    if (_liveSession != null) {
      final GeminiLiveSession liveSession = _liveSession;
      final List<FunctionResponse> functionResponses = content.parts
          .map((Part part) => part.functionResponse)
          .whereType<FunctionResponse>()
          .toList();
      if (functionResponses.length == content.parts.length &&
          functionResponses.isNotEmpty) {
        await liveSession.sendToolResponses(
          functionResponses: functionResponses,
        );
      } else {
        await liveSession.sendContent(
          turns: <Content>[content.copyWith()],
          turnComplete: true,
        );
      }
      await _ensureLiveReceiveLoop();
      return;
    }

    _history.add(content.copyWith());
    await _dispatchFallback();
  }

  @override
  Future<void> sendRealtime(RealtimeBlob blob) async {
    if (_liveSession != null) {
      if (_isGemini3xLive(_modelVersion) ||
          _isGemini35LiveTranslate(_modelVersion)) {
        if (blob.mimeType.startsWith('audio/')) {
          return _liveSession.sendRealtimeAudio(blob: blob);
        }
        if (blob.mimeType.startsWith('image/')) {
          return _liveSession.sendRealtimeVideo(blob: blob);
        }
        developer.log(
          'Blob not sent. Unknown or empty mime type for sendRealtime: ${blob.mimeType}',
          name: 'adk_dart.models.gemini_live',
        );
        return;
      }
      return _liveSession.sendRealtimeInput(blob: blob);
    }

    final Content realtimeContent = Content(
      role: 'user',
      parts: <Part>[
        Part.fromInlineData(mimeType: blob.mimeType, data: blob.data),
      ],
    );
    return sendContent(realtimeContent);
  }

  @override
  Future<void> sendActivityStart() async {
    if (_liveSession != null) {
      await _liveSession.sendActivityStart();
    }
  }

  @override
  Future<void> sendActivityEnd() async {
    if (_liveSession != null) {
      await _liveSession.sendActivityEnd();
    }
  }

  @override
  Stream<LlmResponse> receive() => _responses.stream;

  @override
  Future<void> sendContextUpdate({
    String? systemInstruction,
    List<ToolDeclaration>? tools,
  }) async {
    if (!_isGemini3xLive(_modelVersion)) {
      throw StateError(
        'Context updates need a Gemini 3.x Live model, not $_modelVersion.',
      );
    }
    if (_liveSession != null) {
      await _liveSession.sendContextUpdate(
        systemInstruction:
            systemInstruction != null && systemInstruction.isNotEmpty
            ? Content(
                role: 'system',
                parts: <Part>[Part.text(systemInstruction)],
              )
            : null,
        tools: tools,
      );
      return;
    }
    if (systemInstruction != null && systemInstruction.isNotEmpty) {
      _initialRequest.config.systemInstruction = systemInstruction;
    }
    if (tools != null) {
      _initialRequest.config.tools = tools
          .map((ToolDeclaration tool) => tool.copyWith())
          .toList();
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    if (_liveSubscription != null) {
      await _liveSubscription!.cancel();
      _liveSubscription = null;
    }
    await _lastDispatch;
    if (_liveSession != null) {
      await _liveSession.close();
    }
    await _responses.close();
  }

  Future<void> _dispatchFallback() {
    _lastDispatch = _lastDispatch.then((_) async {
      if (_closed) {
        return;
      }

      final LlmRequest request = _initialRequest.sanitizedForModelCall();
      request.contents = _history
          .map((Content content) => content.copyWith())
          .toList();

      await for (final LlmResponse response in _model.generateContent(
        request,
        stream: true,
      )) {
        if (_closed) {
          return;
        }
        _responses.add(response.copyWith());
      }
    });
    return _lastDispatch;
  }

  Future<void> _ensureLiveReceiveLoop() async {
    if (_liveSession == null || _liveSubscription != null || _closed) {
      return;
    }

    _liveSubscription = _liveSession.receive().listen(
      (GeminiLiveSessionMessage message) {
        _handleLiveMessage(message);
      },
      onDone: () {
        _liveSubscription = null;
      },
      onError: (Object error, StackTrace stackTrace) {
        if (_closed) {
          return;
        }
        _responses.addError(
          RecoverableLiveConnectionException(error),
          stackTrace,
        );
      },
      cancelOnError: false,
    );
  }

  void _handleLiveMessage(GeminiLiveSessionMessage message) {
    if (_closed) {
      return;
    }

    final GeminiUsageMetadata? usageMetadata = message.usageMetadata;
    if (usageMetadata != null) {
      _responses.add(
        LlmResponse(
          usageMetadata: usageMetadata.toJson(),
          modelVersion: _modelVersion,
          liveSessionId: _liveSession?.liveSessionId,
        ),
      );
    }

    final GeminiServerContentPayload? serverContent = message.serverContent;
    if (serverContent != null) {
      _handleServerContent(serverContent);
    }

    final GeminiToolCallPayload? toolCall = message.toolCall;
    if (toolCall != null && toolCall.functionCalls.isNotEmpty) {
      _flushTextIfPresent();
      final List<Part> parts = toolCall.functionCalls
          .map(
            (FunctionCall functionCall) =>
                Part(functionCall: functionCall.copyWith()),
          )
          .toList();
      _responses.add(
        LlmResponse(
          content: Content(role: 'model', parts: parts),
          modelVersion: _modelVersion,
          liveSessionId: _liveSession?.liveSessionId,
        ),
      );
    }

    final GeminiToolCallCancellationPayload? toolCallCancellation =
        message.toolCallCancellation;
    if (toolCallCancellation != null && toolCallCancellation.ids.isNotEmpty) {
      _flushTextIfPresent();
      _responses.add(
        LlmResponse(
          interrupted: true,
          liveSessionId: _liveSession?.liveSessionId,
          customMetadata: <String, Object?>{
            'tool_call_cancellation_ids': List<String>.from(
              toolCallCancellation.ids,
            ),
          },
        ),
      );
    }

    if (message.sessionResumptionUpdate != null) {
      _responses.add(
        LlmResponse(
          liveSessionResumptionUpdate: message.sessionResumptionUpdate,
          liveSessionId: _liveSession?.liveSessionId,
        ),
      );
    }

    if (message.goAway != null) {
      _responses.add(
        LlmResponse(
          goAway: message.goAway,
          liveSessionId: _liveSession?.liveSessionId,
        ),
      );
    }

    if (message.voiceActivity != null) {
      _responses.add(
        LlmResponse(
          voiceActivity: message.voiceActivity,
          liveSessionId: _liveSession?.liveSessionId,
        ),
      );
    }
  }

  void _handleServerContent(GeminiServerContentPayload serverContent) {
    if (serverContent.groundingMetadata != null) {
      _lastGroundingMetadata = _mergeGroundingMetadata(
        _lastGroundingMetadata,
        serverContent.groundingMetadata,
      );
    }

    final Content? content = serverContent.modelTurn;
    if (content != null && content.parts.isNotEmpty) {
      final bool willFlush =
          serverContent.turnComplete || serverContent.interrupted;
      final Set<int> flushedIndices = <int>{};
      final List<int> accumulatedIndices = <int>[];
      bool hasTextPart = false;

      for (int i = 0; i < content.parts.length; i += 1) {
        final Part part = content.parts[i];
        if (part.text != null && part.text!.isNotEmpty) {
          final bool currentIsThought = part.thought;
          if (_textBuffer.isNotEmpty && currentIsThought != _isThoughtBuffer) {
            _flushTextIfPresent(groundingMetadata: _lastGroundingMetadata);
            _lastGroundingMetadata = null;
            flushedIndices.addAll(accumulatedIndices);
            accumulatedIndices.clear();
          }
          _textBuffer += part.text!;
          _isThoughtBuffer = currentIsThought;
          hasTextPart = true;
          accumulatedIndices.add(i);
        } else if (_textBuffer.isNotEmpty && part.inlineData == null) {
          _flushTextIfPresent(groundingMetadata: _lastGroundingMetadata);
          _lastGroundingMetadata = null;
          flushedIndices.addAll(accumulatedIndices);
          accumulatedIndices.clear();
        }
      }
      if (willFlush) {
        flushedIndices.addAll(accumulatedIndices);
        accumulatedIndices.clear();
      }

      final List<Part> remainingParts = flushedIndices.isEmpty
          ? content.parts.map((Part p) => p.copyWith()).toList()
          : <Part>[
              for (int i = 0; i < content.parts.length; i += 1)
                if (!flushedIndices.contains(i)) content.parts[i].copyWith(),
            ];
      if (remainingParts.isNotEmpty) {
        _responses.add(
          LlmResponse(
            content: Content(role: content.role, parts: remainingParts),
            groundingMetadata: serverContent.turnComplete
                ? null
                : serverContent.groundingMetadata,
            interrupted: serverContent.interrupted,
            partial: hasTextPart ? true : null,
            modelVersion: _modelVersion,
            liveSessionId: _liveSession?.liveSessionId,
            turnCompleteReason: serverContent.turnCompleteReason,
          ),
        );
      }
    } else if (serverContent.groundingMetadata != null &&
        !serverContent.turnComplete) {
      _responses.add(
        LlmResponse(
          groundingMetadata: serverContent.groundingMetadata,
          interrupted: serverContent.interrupted,
          modelVersion: _modelVersion,
          liveSessionId: _liveSession?.liveSessionId,
          turnCompleteReason: serverContent.turnCompleteReason,
        ),
      );
    }

    _processTranscription(
      event: serverContent.inputTranscription,
      isInput: true,
    );
    _processTranscription(
      event: serverContent.outputTranscription,
      isInput: false,
    );

    if (serverContent.interrupted ||
        serverContent.turnComplete ||
        serverContent.generationComplete) {
      _flushPendingTranscriptions(force: true);
    }

    if (serverContent.turnComplete) {
      _flushTextIfPresent(groundingMetadata: _lastGroundingMetadata);
      _lastGroundingMetadata = null;
      _responses.add(
        LlmResponse(
          turnComplete: true,
          interrupted: serverContent.interrupted,
          turnCompleteReason: serverContent.turnCompleteReason,
          interactionStatus: serverContent.interactionStatus,
          liveSessionId: _liveSession?.liveSessionId,
        ),
      );
      return;
    }

    if (serverContent.interrupted) {
      _flushTextIfPresent(groundingMetadata: _lastGroundingMetadata);
      _lastGroundingMetadata = null;
      _responses.add(
        LlmResponse(
          interrupted: true,
          liveSessionId: _liveSession?.liveSessionId,
        ),
      );
    }
  }

  void _processTranscription({
    required GeminiTranscriptionEvent? event,
    required bool isInput,
  }) {
    if (event == null) {
      return;
    }
    if (event.text != null && event.text!.isNotEmpty) {
      if (isInput) {
        _inputTranscriptionText += event.text!;
      } else {
        _outputTranscriptionText += event.text!;
      }
      _responses.add(
        LlmResponse(
          partial: true,
          inputTranscription: isInput
              ? <String, Object?>{'text': event.text!, 'finished': false}
              : null,
          outputTranscription: !isInput
              ? <String, Object?>{'text': event.text!, 'finished': false}
              : null,
          liveSessionId: _liveSession?.liveSessionId,
        ),
      );
    }

    if (event.finished) {
      _flushPendingTranscriptions(force: true, onlyInput: isInput);
    }
  }

  void _flushPendingTranscriptions({bool force = false, bool? onlyInput}) {
    if (onlyInput == null || onlyInput) {
      if (_inputTranscriptionText.isNotEmpty || force) {
        if (_inputTranscriptionText.isNotEmpty) {
          _responses.add(
            LlmResponse(
              partial: false,
              inputTranscription: <String, Object?>{
                'text': _inputTranscriptionText,
                'finished': true,
              },
              liveSessionId: _liveSession?.liveSessionId,
            ),
          );
          _inputTranscriptionText = '';
        }
      }
    }
    if (onlyInput == null || !onlyInput) {
      if (_outputTranscriptionText.isNotEmpty || force) {
        if (_outputTranscriptionText.isNotEmpty) {
          _responses.add(
            LlmResponse(
              partial: false,
              outputTranscription: <String, Object?>{
                'text': _outputTranscriptionText,
                'finished': true,
              },
              liveSessionId: _liveSession?.liveSessionId,
            ),
          );
          _outputTranscriptionText = '';
        }
      }
    }
  }

  void _flushTextIfPresent({Object? groundingMetadata}) {
    if (_textBuffer.isEmpty) {
      return;
    }
    _responses.add(
      LlmResponse(
        content: Content(
          role: 'model',
          parts: <Part>[Part.text(_textBuffer, thought: _isThoughtBuffer)],
        ),
        groundingMetadata: groundingMetadata,
        modelVersion: _modelVersion,
        liveSessionId: _liveSession?.liveSessionId,
      ),
    );
    _textBuffer = '';
    _isThoughtBuffer = false;
  }

  static Object? _mergeGroundingMetadata(Object? existing, Object? incoming) {
    if (existing == null) {
      return incoming;
    }
    if (incoming == null) {
      return existing;
    }
    if (existing is! Map || incoming is! Map) {
      return incoming;
    }
    final Map<String, Object?> merged = existing.map(
      (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
    );
    final Map<String, Object?> next = incoming.map(
      (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
    );

    final String chunksKey = merged.containsKey('grounding_chunks') ||
            next.containsKey('grounding_chunks')
        ? 'grounding_chunks'
        : 'groundingChunks';
    final String supportsKey = merged.containsKey('grounding_supports') ||
            next.containsKey('grounding_supports')
        ? 'grounding_supports'
        : 'groundingSupports';
    final int chunkOffset = (merged[chunksKey] as List<Object?>?)?.length ?? 0;

    for (final MapEntry<String, Object?> entry in next.entries) {
      final String key = entry.key;
      final Object? val = entry.value;
      if (val is List && val.every((Object? x) => x is String)) {
        final List<Object?> existingList = List<Object?>.from(
          (merged[key] as List<Object?>?) ?? const <Object?>[],
        );
        for (final Object? item in val) {
          if (!existingList.contains(item)) {
            existingList.add(item);
          }
        }
        merged[key] = existingList;
      } else if (key == chunksKey && val is List) {
        final List<Object?> existingChunks = List<Object?>.from(
          (merged[chunksKey] as List<Object?>?) ?? const <Object?>[],
        )..addAll(val);
        merged[chunksKey] = existingChunks;
      } else if (key == supportsKey && val is List) {
        final List<Object?> existingSupports = List<Object?>.from(
          (merged[supportsKey] as List<Object?>?) ?? const <Object?>[],
        );
        for (final Object? supportObj in val) {
          if (supportObj is Map) {
            final Map<String, Object?> support = supportObj.map(
              (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
            );
            final String idxKey = support.containsKey('grounding_chunk_indices')
                ? 'grounding_chunk_indices'
                : 'groundingChunkIndices';
            final Object? rawIndices = support[idxKey];
            if (rawIndices is List && rawIndices.isNotEmpty) {
              support[idxKey] = <int>[
                for (final Object? idx in rawIndices)
                  if (idx is int) idx + chunkOffset,
              ];
            }
            existingSupports.add(support);
          } else {
            existingSupports.add(supportObj);
          }
        }
        merged[supportsKey] = existingSupports;
      } else {
        merged[key] = val;
      }
    }
    return merged;
  }
}

bool _isGemini35LiveTranslate(String? modelString) {
  if (modelString == null || modelString.isEmpty) {
    return false;
  }
  final String modelName = extractModelName(modelString);
  return modelName.startsWith('gemini-3.5-live-translate');
}

bool _isGemini3xLive(String? modelString) {
  if (modelString == null || modelString.isEmpty) {
    return false;
  }
  final String modelName = extractModelName(modelString);
  return modelName.startsWith('gemini-3.') &&
      modelName.contains('-live') &&
      !_isGemini35LiveTranslate(modelString);
}
