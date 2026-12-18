/// Normalized model response payload definitions.
library;

import '../types/content.dart';

/// Normalized model response emitted by LLM adapters.
class LlmResponse {
  /// Creates an LLM response.
  LlmResponse({
    this.modelVersion,
    this.content,
    this.partial,
    this.turnComplete,
    this.turnCompleteReason,
    this.interactionStatus,
    this.finishReason,
    this.errorCode,
    this.errorMessage,
    this.interrupted,
    this.customMetadata,
    this.usageMetadata,
    this.cacheCreationTokenCount,
    this.inputTranscription,
    this.outputTranscription,
    this.avgLogprobs,
    this.logprobsResult,
    this.cacheMetadata,
    this.citationMetadata,
    this.groundingMetadata,
    this.urlContextMetadata,
    this.interactionId,
    this.environmentId,
    this.liveSessionId,
    this.liveSessionResumptionUpdate,
    this.goAway,
    this.voiceActivity,
  });

  /// Backend model version that produced this response.
  String? modelVersion;

  /// Generated content payload.
  Content? content;

  /// Whether this response is an incomplete fragment of a larger response.
  ///
  /// Only used for streaming mode.
  bool? partial;

  /// Whether the model turn has completed.
  bool? turnComplete;

  /// The reason why the turn is complete (streaming/live mode).
  String? turnCompleteReason;

  /// Activity status of the live session, reported with [turnComplete]
  /// (e.g. `'IN_PROGRESS'` or `'IDLE'`).
  String? interactionStatus;

  /// Backend-specific finish reason string.
  String? finishReason;

  /// Backend-specific error code.
  String? errorCode;

  /// Human-readable error message.
  String? errorMessage;

  /// Whether generation was interrupted externally.
  bool? interrupted;

  /// Optional custom metadata attached by middleware.
  Map<String, dynamic>? customMetadata;

  /// Provider usage metadata payload.
  Object? usageMetadata;

  /// Number of tokens written into the prompt cache during this call.
  ///
  /// Populated for providers (such as Anthropic and Bedrock) that report cache
  /// write tokens separately from [usageMetadata].
  int? cacheCreationTokenCount;

  /// Provider input transcription payload.
  Object? inputTranscription;

  /// Provider output transcription payload.
  Object? outputTranscription;

  /// Average log probability for generated tokens.
  double? avgLogprobs;

  /// Provider log-probability detail payload.
  Object? logprobsResult;

  /// Provider cache metadata payload.
  Object? cacheMetadata;

  /// Provider citation metadata payload.
  Object? citationMetadata;

  /// Provider grounding metadata payload.
  Object? groundingMetadata;

  /// Provider URL context metadata payload.
  Object? urlContextMetadata;

  /// Provider interaction identifier for tracing.
  String? interactionId;

  /// Provider execution environment ID for sandboxing.
  String? environmentId;

  /// Provider live-session identifier for bidi/live runs.
  String? liveSessionId;

  /// Provider session-resumption control payload for live reconnects.
  Object? liveSessionResumptionUpdate;

  /// Provider go-away control payload for live reconnects.
  Object? goAway;

  /// Optional voice activity payload received from Live API.
  VoiceActivity? voiceActivity;

  /// Returns function-call parts embedded in [content].
  List<FunctionCall> getFunctionCalls() {
    final Content? value = content;
    if (value == null) {
      return const <FunctionCall>[];
    }

    final List<FunctionCall> calls = <FunctionCall>[];
    for (final Part part in value.parts) {
      if (part.functionCall != null) {
        calls.add(part.functionCall!);
      }
    }
    return calls;
  }

  /// Returns function-response parts embedded in [content].
  List<FunctionResponse> getFunctionResponses() {
    final Content? value = content;
    if (value == null) {
      return const <FunctionResponse>[];
    }

    final List<FunctionResponse> responses = <FunctionResponse>[];
    for (final Part part in value.parts) {
      if (part.functionResponse != null) {
        responses.add(part.functionResponse!);
      }
    }
    return responses;
  }

  /// Returns a copy of this response with optional overrides.
  LlmResponse copyWith({
    Object? modelVersion = _sentinel,
    Object? content = _sentinel,
    Object? partial = _sentinel,
    Object? turnComplete = _sentinel,
    Object? turnCompleteReason = _sentinel,
    Object? interactionStatus = _sentinel,
    Object? finishReason = _sentinel,
    Object? errorCode = _sentinel,
    Object? errorMessage = _sentinel,
    Object? interrupted = _sentinel,
    Object? customMetadata = _sentinel,
    Object? usageMetadata = _sentinel,
    Object? cacheCreationTokenCount = _sentinel,
    Object? inputTranscription = _sentinel,
    Object? outputTranscription = _sentinel,
    Object? avgLogprobs = _sentinel,
    Object? logprobsResult = _sentinel,
    Object? cacheMetadata = _sentinel,
    Object? citationMetadata = _sentinel,
    Object? groundingMetadata = _sentinel,
    Object? urlContextMetadata = _sentinel,
    Object? interactionId = _sentinel,
    Object? environmentId = _sentinel,
    Object? liveSessionId = _sentinel,
    Object? liveSessionResumptionUpdate = _sentinel,
    Object? goAway = _sentinel,
    Object? voiceActivity = _sentinel,
  }) {
    return LlmResponse(
      modelVersion: identical(modelVersion, _sentinel)
          ? this.modelVersion
          : modelVersion as String?,
      content: identical(content, _sentinel)
          ? this.content?.copyWith()
          : content as Content?,
      partial: identical(partial, _sentinel) ? this.partial : partial as bool?,
      turnComplete: identical(turnComplete, _sentinel)
          ? this.turnComplete
          : turnComplete as bool?,
      turnCompleteReason: identical(turnCompleteReason, _sentinel)
          ? this.turnCompleteReason
          : turnCompleteReason as String?,
      interactionStatus: identical(interactionStatus, _sentinel)
          ? this.interactionStatus
          : interactionStatus as String?,
      finishReason: identical(finishReason, _sentinel)
          ? this.finishReason
          : finishReason as String?,
      errorCode: identical(errorCode, _sentinel)
          ? this.errorCode
          : errorCode as String?,
      errorMessage: identical(errorMessage, _sentinel)
          ? this.errorMessage
          : errorMessage as String?,
      interrupted: identical(interrupted, _sentinel)
          ? this.interrupted
          : interrupted as bool?,
      customMetadata: identical(customMetadata, _sentinel)
          ? this.customMetadata == null
                ? null
                : Map<String, dynamic>.from(this.customMetadata!)
          : customMetadata as Map<String, dynamic>?,
      usageMetadata: identical(usageMetadata, _sentinel)
          ? this.usageMetadata
          : usageMetadata,
      cacheCreationTokenCount: identical(cacheCreationTokenCount, _sentinel)
          ? this.cacheCreationTokenCount
          : cacheCreationTokenCount as int?,
      inputTranscription: identical(inputTranscription, _sentinel)
          ? this.inputTranscription
          : inputTranscription,
      outputTranscription: identical(outputTranscription, _sentinel)
          ? this.outputTranscription
          : outputTranscription,
      avgLogprobs: identical(avgLogprobs, _sentinel)
          ? this.avgLogprobs
          : avgLogprobs as double?,
      logprobsResult: identical(logprobsResult, _sentinel)
          ? this.logprobsResult
          : logprobsResult,
      cacheMetadata: identical(cacheMetadata, _sentinel)
          ? this.cacheMetadata
          : cacheMetadata,
      citationMetadata: identical(citationMetadata, _sentinel)
          ? this.citationMetadata
          : citationMetadata,
      groundingMetadata: identical(groundingMetadata, _sentinel)
          ? this.groundingMetadata
          : groundingMetadata,
      urlContextMetadata: identical(urlContextMetadata, _sentinel)
          ? this.urlContextMetadata
          : urlContextMetadata,
      interactionId: identical(interactionId, _sentinel)
          ? this.interactionId
          : interactionId as String?,
      environmentId: identical(environmentId, _sentinel)
          ? this.environmentId
          : environmentId as String?,
      liveSessionId: identical(liveSessionId, _sentinel)
          ? this.liveSessionId
          : liveSessionId as String?,
      liveSessionResumptionUpdate:
          identical(liveSessionResumptionUpdate, _sentinel)
          ? this.liveSessionResumptionUpdate
          : liveSessionResumptionUpdate,
      goAway: identical(goAway, _sentinel) ? this.goAway : goAway,
      voiceActivity: identical(voiceActivity, _sentinel)
          ? this.voiceActivity?.copyWith()
          : voiceActivity as VoiceActivity?,
    );
  }
}

const Object _sentinel = Object();
