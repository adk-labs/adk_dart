/// Retry defaults for evaluation-related model requests.
library;

import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;

import '../agents/callback_context.dart';
import '../models/base_llm.dart';
import '../models/google_llm.dart';
import '../models/llm_request.dart';
import '../models/llm_response.dart';
import '../plugins/base_plugin.dart';

const int _genaiDefaultRetryAttempts = 5;
const double _genaiDefaultInitialDelay = 1.0;
const double _genaiDefaultMaxDelay = 60.0;
const double _genaiDefaultExpBase = 2.0;
const double _genaiDefaultJitter = 1.0;

final math.Random _retryRandom = math.Random();

double _delayOrDefault(double? value, double defaultValue) =>
    value ?? defaultValue;

bool _isUnretriedTimeoutError(Object error, BaseLlm model) {
  if (error is! TimeoutException) {
    return false;
  }
  // GeminiRestApiClient already retries TimeoutException internally when no
  // custom restTransport is injected; skip evaluator-level retries to avoid
  // multiplying retry attempts.
  if (model is Gemini && model.restTransport == null) {
    return false;
  }
  return true;
}

/// Runs a non-streaming judge LLM call, retrying unretried client timeouts.
Future<LlmResponse?> generateContentWithTimeoutRetry({
  required BaseLlm model,
  required LlmRequest llmRequest,
}) async {
  final HttpRetryOptions? retryOptions =
      llmRequest.config.httpOptions?.retryOptions;
  final int attempts = retryOptions == null
      ? 1
      : (retryOptions.attempts ?? _genaiDefaultRetryAttempts);
  if (attempts <= 1) {
    await for (final LlmResponse response in model.generateContent(
      llmRequest,
      stream: false,
    )) {
      return response;
    }
    return null;
  }

  final double initialDelay = _delayOrDefault(
    retryOptions?.initialDelay,
    _genaiDefaultInitialDelay,
  );
  final double maxDelay = _delayOrDefault(
    retryOptions?.maxDelay,
    _genaiDefaultMaxDelay,
  );
  final double expBase = _delayOrDefault(
    retryOptions?.expBase,
    _genaiDefaultExpBase,
  );
  final double jitter = _delayOrDefault(
    retryOptions?.jitter,
    _genaiDefaultJitter,
  );
  final String modelName = (llmRequest.model != null && llmRequest.model!.isNotEmpty)
      ? llmRequest.model!
      : model.model;

  for (int attempt = 1; attempt <= attempts; attempt += 1) {
    try {
      await for (final LlmResponse response in model.generateContent(
        llmRequest,
        stream: false,
      )) {
        return response;
      }
      return null;
    } catch (error) {
      if (attempt >= attempts || !_isUnretriedTimeoutError(error, model)) {
        rethrow;
      }
      final double expDelay = initialDelay * math.pow(expBase, attempt - 1);
      final double jitterOffset = jitter > 0
          ? _retryRandom.nextDouble() * jitter
          : 0.0;
      final double sleepSeconds = math.min(maxDelay, expDelay + jitterOffset);
      developer.log(
        'Retrying judge LLM call for $modelName in '
        '${sleepSeconds.toStringAsFixed(2)} seconds (attempt $attempt) after '
        '${error.runtimeType}: $error',
        name: 'adk_dart.evaluation.retry',
      );
      if (sleepSeconds > 0) {
        await Future<void>.delayed(
          Duration(microseconds: (sleepSeconds * 1000000).round()),
        );
      }
    }
  }
  return null;
}

/// The HTTP status codes considered retryable by default.
const List<int> retryHttpStatusCodes = <int>[
  408, // Request timeout.
  429, // Too many requests.
  500, // Internal server error.
  502, // Bad gateway.
  503, // Service unavailable.
  504, // Gateway timeout.
  529, // Overloaded.
];

/// The default HTTP retry strategy for evaluator model calls.
final HttpRetryOptions defaultHttpRetryOptions = HttpRetryOptions(
  attempts: 7,
  initialDelay: 5.0,
  maxDelay: 120.0,
  expBase: 2.0,
  httpStatusCodes: retryHttpStatusCodes,
);

/// Adds [defaultHttpRetryOptions] when [llmRequest] has no retry settings.
void addDefaultRetryOptionsIfNotPresent(LlmRequest llmRequest) {
  llmRequest.config.httpOptions ??= HttpOptions();
  llmRequest.config.httpOptions!.retryOptions ??= defaultHttpRetryOptions;
}

/// Plugin that ensures default retry options on outgoing model requests.
class EnsureRetryOptionsPlugin extends BasePlugin {
  /// Creates a plugin that injects default retry options.
  EnsureRetryOptionsPlugin() : super(name: 'ensure_retry_options_plugin');

  @override
  Future<LlmResponse?> beforeModelCallback({
    required CallbackContext callbackContext,
    required LlmRequest llmRequest,
  }) async {
    addDefaultRetryOptionsIfNotPresent(llmRequest);
    return null;
  }
}
