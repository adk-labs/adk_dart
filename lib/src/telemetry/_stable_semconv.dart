/// Helpers for building log bodies that follow the stable OTel GenAI semconv.
///
/// Centralizes the construction of `gen_ai.system.message`,
/// `gen_ai.user.message`, and `gen_ai.choice` log bodies so that both the
/// tracing layer and exporters share the same shape.
library;

import '../models/llm_request.dart';
import '../models/llm_response.dart';
import '../types/content.dart';
import '_experimental_semconv.dart' show isReportedFinishReason;
import 'tracing.dart' show TelemetryConfig;

/// Stable OTel GenAI semantic-convention event name for system messages.
const String genAiSystemMessageEvent = 'gen_ai.system.message';

/// Stable OTel GenAI semantic-convention event name for user messages.
const String genAiUserMessageEvent = 'gen_ai.user.message';

/// Stable OTel GenAI semantic-convention event name for choice messages.
const String genAiChoiceEvent = 'gen_ai.choice';

/// Placeholder inserted when prompt/response content capture is disabled.
const String stableUserContentElided = '<elided>';

Object? _serializeWithElision(
  Object? content, {
  required bool captureContent,
  Object? Function(Object?)? serializeContent,
}) {
  if (!captureContent) {
    return stableUserContentElided;
  }
  if (content == null) {
    return null;
  }
  if (serializeContent != null) {
    return serializeContent(content);
  }
  return content;
}

/// Builds the body for a `gen_ai.system.message` log event.
Map<String, Object?> systemMessageBody(
  LlmRequest llmRequest,
  TelemetryConfig telemetryConfig, {
  bool doNotElide = false,
  Map<String, String>? environment,
  Object? Function(Object?)? serializeContent,
}) {
  final bool captureContent =
      doNotElide ||
      telemetryConfig.resolveShouldAddContentToLogs(environment: environment);
  return <String, Object?>{
    'content': _serializeWithElision(
      llmRequest.config.systemInstruction,
      captureContent: captureContent,
      serializeContent: serializeContent,
    ),
  };
}

/// Builds the body for a single `gen_ai.user.message` log event.
Map<String, Object?> userMessageBody(
  Content? content,
  TelemetryConfig telemetryConfig, {
  bool doNotElide = false,
  Map<String, String>? environment,
  Object? Function(Object?)? serializeContent,
}) {
  final bool captureContent =
      doNotElide ||
      telemetryConfig.resolveShouldAddContentToLogs(environment: environment);
  return <String, Object?>{
    'content': _serializeWithElision(
      content,
      captureContent: captureContent,
      serializeContent: serializeContent,
    ),
  };
}

/// Builds the body for a `gen_ai.choice` log event.
Map<String, Object?> choiceBody(
  LlmResponse? llmResponse,
  TelemetryConfig telemetryConfig, {
  bool doNotElide = false,
  Map<String, String>? environment,
  Object? Function(Object?)? serializeContent,
}) {
  if (llmResponse == null) {
    return <String, Object?>{'content': null, 'index': 0};
  }
  final bool captureContent =
      doNotElide ||
      telemetryConfig.resolveShouldAddContentToLogs(environment: environment);
  final Map<String, Object?> body = <String, Object?>{
    'content': _serializeWithElision(
      llmResponse.content,
      captureContent: captureContent,
      serializeContent: serializeContent,
    ),
    'index': 0,
  };
  if (isReportedFinishReason(llmResponse.finishReason)) {
    body['finish_reason'] = llmResponse.finishReason;
  }
  return body;
}
