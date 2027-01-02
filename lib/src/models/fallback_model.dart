/// A model that falls back to backup models when a call fails.
library;

import 'dart:async';
import 'dart:developer' as developer;

import 'anthropic_llm.dart';
import 'apigee_llm.dart';
import 'base_llm.dart';
import 'base_llm_connection.dart';
import 'capabilities.dart';
import 'gemini_rest_api_client.dart';
import 'google_llm.dart';
import 'lite_llm.dart';
import 'llm_request.dart';
import 'llm_response.dart';
import 'registry.dart';
import '../types/content.dart';

String _modelName(Object entry) {
  if (entry is BaseLlm) {
    return entry.model;
  }
  if (entry is String) {
    return entry;
  }
  throw ArgumentError('Model entry must be a String or BaseLlm, got: $entry');
}

int? _extractStatusCode(Object error) {
  if (error is GeminiRestApiException) {
    return error.statusCode;
  }
  if (error is ResourceExhaustedModelException) {
    return error.statusCode;
  }
  if (error is LiteLlmException) {
    return error.statusCode;
  }
  if (error is AnthropicApiException) {
    return error.statusCode;
  }
  if (error is ChatCompletionsHttpException) {
    return error.statusCode;
  }
  if (error is RecoverableLiveConnectionException) {
    return error.code;
  }

  try {
    final dynamic dynamicError = error;
    final Object? status = dynamicError.statusCode;
    if (status is int) {
      return status;
    }
  } catch (_) {}

  try {
    final dynamic dynamicError = error;
    final Object? code = dynamicError.code;
    if (code is int) {
      return code;
    }
  } catch (_) {}

  return null;
}

class _RequestSnapshot {
  _RequestSnapshot({
    required this.contents,
    required this.transientContentIndices,
    required this.toolAppendedContentIndices,
    required this.config,
    required this.liveConnectConfig,
    required this.dynamicInstructions,
    required this.isManagedAgent,
    required this.hasStaticInstruction,
    required this.staticInstructionPrefixEndIndex,
  });

  final List<Content> contents;
  final List<int> transientContentIndices;
  final List<int> toolAppendedContentIndices;
  final GenerateContentConfig config;
  final LiveConnectConfig liveConnectConfig;
  final List<String> dynamicInstructions;
  final bool isManagedAgent;
  final bool hasStaticInstruction;
  final int? staticInstructionPrefixEndIndex;

  factory _RequestSnapshot.of(LlmRequest request) {
    final List<Content> copiedContents = <Content>[];
    final List<int> transientIndices = <int>[];
    final List<int> toolAppendedIndices = <int>[];
    for (int i = 0; i < request.contents.length; i += 1) {
      final Content content = request.contents[i];
      copiedContents.add(content.copyWith());
      if (isTransientUserContent(request, content)) {
        transientIndices.add(i);
      }
      if (isToolAppendedContent(request, content)) {
        toolAppendedIndices.add(i);
      }
    }
    return _RequestSnapshot(
      contents: copiedContents,
      transientContentIndices: transientIndices,
      toolAppendedContentIndices: toolAppendedIndices,
      config: request.config.copyWith(),
      liveConnectConfig: request.liveConnectConfig.copyWith(),
      dynamicInstructions: List<String>.from(request.dynamicInstructions),
      isManagedAgent: request.isManagedAgent,
      hasStaticInstruction: request.hasStaticInstruction,
      staticInstructionPrefixEndIndex: request.staticInstructionPrefixEndIndex,
    );
  }

  void restore(LlmRequest request) {
    final List<Content> restoredContents = contents
        .map((Content c) => c.copyWith())
        .toList();
    final List<Content> restoredTransient = <Content>[
      for (final int index in transientContentIndices)
        if (index >= 0 && index < restoredContents.length)
          restoredContents[index],
    ];
    final List<Content> restoredToolAppended = <Content>[
      for (final int index in toolAppendedContentIndices)
        if (index >= 0 && index < restoredContents.length)
          restoredContents[index],
    ];
    request.contents = restoredContents;
    request.setTransientUserContents(restoredTransient);
    request.setToolAppendedContents(restoredToolAppended);
    request.config = config.copyWith();
    request.liveConnectConfig = liveConnectConfig.copyWith();
    request
      ..clearDynamicInstructions()
      ..appendDynamicInstructions(dynamicInstructions);
    request.isManagedAgent = isManagedAgent;
    request.hasStaticInstruction = hasStaticInstruction;
    request.staticInstructionPrefixEndIndex = staticInstructionPrefixEndIndex;
    // Deliberately leaves LlmRequest's per-step _resolvedModels cache intact.
  }
}

/// Tries a sequence of models in order, moving on when one fails.
///
/// Each model is tried once. Only failures that carry one of
/// [retriableStatusCodes] trigger a fallback to the next model in the list.
class FallbackModel extends BaseLlm {
  /// Default HTTP status codes that cause the next model to be tried.
  static const Set<int> defaultStatusCodes = <int>{
    429, // Too many requests.
    500, // Internal server error.
    502, // Bad gateway.
    503, // Service unavailable.
    504, // Gateway timeout.
    529, // Overloaded.
  };

  /// Creates a fallback model that delegates to [models] in order.
  FallbackModel({
    required List<Object> models,
    Set<int>? retriableStatusCodes,
    String? model,
  }) : models = List<Object>.unmodifiable(models),
       retriableStatusCodes = retriableStatusCodes != null
           ? Set<int>.unmodifiable(retriableStatusCodes)
           : defaultStatusCodes,
       super(model: _deriveModelName(models, model));

  static String _deriveModelName(List<Object> models, String? model) {
    if (models.isEmpty) {
      throw ArgumentError('models must not be empty');
    }
    final String primaryName = _modelName(models.first);
    if (model != null && model.isNotEmpty && model != primaryName) {
      throw ArgumentError(
        'FallbackModel.model is derived from the first entry of `models` and cannot be set directly: got "$model", expected "$primaryName". List the models to try in `models`.',
      );
    }
    return primaryName;
  }

  /// The models to try, in order.
  ///
  /// The first entry is the primary model.
  final List<Object> models;

  /// The HTTP status codes that cause the next model to be tried.
  final Set<int> retriableStatusCodes;

  final Map<String, BaseLlm> _resolved = <String, BaseLlm>{};
  List<(WeakReference<LlmRequest>, int)> _liveOwner =
      <(WeakReference<LlmRequest>, int)>[];

  BaseLlm _delegate(Object entry) {
    if (entry is BaseLlm) {
      return entry;
    }
    if (entry is String) {
      return _resolved.putIfAbsent(entry, () => LLMRegistry.newLlm(entry));
    }
    throw ArgumentError('Model entry must be a String or BaseLlm, got: $entry');
  }

  bool _shouldFallBack(Object error) {
    final int? statusCode = _extractStatusCode(error);
    return statusCode != null && retriableStatusCodes.contains(statusCode);
  }

  @override
  LlmCapabilities get capabilities => _delegate(models.first).capabilities;

  @override
  bool get supportsDynamicInstructionRouting {
    final List<String> unresolved = <String>[];
    for (final Object entry in models) {
      if (entry is BaseLlm) {
        if (!entry.supportsDynamicInstructionRouting) {
          return false;
        }
      } else if (entry is String) {
        final BaseLlm? built = _resolved[entry];
        if (built != null) {
          if (!built.supportsDynamicInstructionRouting) {
            return false;
          }
        } else {
          unresolved.add(entry);
        }
      } else {
        return false;
      }
    }
    for (final String modelName in unresolved) {
      if (!_modelNameSupportsDynamicInstructionRouting(modelName)) {
        return false;
      }
    }
    return true;
  }

  static bool _modelNameSupportsDynamicInstructionRouting(String model) {
    try {
      final LlmFactory factory = LLMRegistry.resolve(model);
      return factory(model).supportsDynamicInstructionRouting;
    } catch (error) {
      developer.log(
        'Assuming model "$model" does not support dynamic instruction routing '
        'after resolution/instantiation failed: $error',
        name: 'adk_dart.models.fallback',
      );
      return false;
    }
  }

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final int lastIndex = models.length - 1;

    for (int index = 0; index < models.length; index++) {
      final BaseLlm delegate = _delegate(models[index]);
      final _RequestSnapshot? pristine = index < lastIndex
          ? _RequestSnapshot.of(request)
          : null;
      request.model = delegate.model;
      bool responseYielded = false;

      try {
        await for (final LlmResponse response in delegate.generateContent(
          request,
          stream: stream,
        )) {
          responseYielded = true;
          yield response;
        }
        return;
      } catch (error) {
        if (responseYielded || !_shouldFallBack(error)) {
          rethrow;
        }
        if (index == lastIndex) {
          rethrow;
        }
        developer.log(
          'Model ${delegate.model} failed with status ${_extractStatusCode(error)}; falling back to next model.',
          name: 'adk_dart.models.fallback',
        );
        pristine?.restore(request);
      }
    }
  }

  void _rememberLiveOwner(LlmRequest request, int index) {
    _liveOwner = <(WeakReference<LlmRequest>, int)>[
      for (final (WeakReference<LlmRequest> ref, int owner) in _liveOwner)
        if (ref.target != null && !identical(ref.target, request)) (ref, owner),
    ];
    _liveOwner.add((WeakReference<LlmRequest>(request), index));
  }

  int? _recallLiveOwner(LlmRequest request) {
    for (final (WeakReference<LlmRequest> ref, int owner) in _liveOwner) {
      if (identical(ref.target, request)) {
        return owner;
      }
    }
    return null;
  }

  bool _ownsSession(Object entry, String? modelName) {
    if (modelName == null) {
      return false;
    }
    if (_modelName(entry) == modelName) {
      return true;
    }
    if (entry is String) {
      final BaseLlm? built = _resolved[entry];
      return built != null && built.model == modelName;
    }
    return false;
  }

  static String? _resumptionHandle(LlmRequest request) {
    final Object? sessionResumption =
        request.liveConnectConfig.sessionResumption;
    if (sessionResumption == null) {
      return null;
    }
    if (sessionResumption is Map) {
      final Object? handle = sessionResumption['handle'];
      return handle is String && handle.isNotEmpty ? handle : null;
    }
    try {
      final dynamic dyn = sessionResumption;
      final Object? handle = dyn.handle;
      return handle is String && handle.isNotEmpty ? handle : null;
    } catch (_) {
      return null;
    }
  }

  List<int> _candidateIndexes(LlmRequest request) {
    if (_resumptionHandle(request) == null) {
      return List<int>.generate(models.length, (int i) => i);
    }

    final int? remembered = _recallLiveOwner(request);
    if (remembered != null) {
      return <int>[remembered];
    }

    final List<int> owner = <int>[
      for (int i = 0; i < models.length; i += 1)
        if (_ownsSession(models[i], request.model)) i,
    ];
    if (owner.length != 1) {
      throw StateError(
        'Cannot resume a live session: the request carries a '
        'session-resumption handle but names model ${request.model}, '
        'which matches ${owner.length} of this FallbackModel\'s models. '
        'Clear the handle to start a fresh session.',
      );
    }
    return owner;
  }

  /// Creates a live connection using the first model that connects successfully.
  @override
  FutureOr<BaseLlmConnection> connect(LlmRequest request) {
    final List<int> candidates = _candidateIndexes(request);
    final int lastPosition = candidates.length - 1;

    for (int position = 0; position < candidates.length; position++) {
      final int index = candidates[position];
      final BaseLlm delegate = _delegate(models[index]);
      final _RequestSnapshot? pristine = position < lastPosition
          ? _RequestSnapshot.of(request)
          : null;
      request.model = delegate.model;

      try {
        final FutureOr<BaseLlmConnection> connection = delegate.connect(
          request,
        );
        if (connection is BaseLlmConnection) {
          _rememberLiveOwner(request, index);
          return connection;
        }
        return _connectAsyncFallback(
          request: request,
          candidates: candidates,
          startPosition: position,
          pending: connection,
          pristine: pristine,
        );
      } catch (error) {
        if (position == lastPosition || !_shouldFallBack(error)) {
          rethrow;
        }
        developer.log(
          'Model ${delegate.model} failed to connect with status ${_extractStatusCode(error)}; falling back to next model.',
          name: 'adk_dart.models.fallback',
        );
        pristine?.restore(request);
      }
    }

    throw StateError('No models available in FallbackModel to connect.');
  }

  Future<BaseLlmConnection> _connectAsyncFallback({
    required LlmRequest request,
    required List<int> candidates,
    required int startPosition,
    required Future<BaseLlmConnection> pending,
    required _RequestSnapshot? pristine,
  }) async {
    final int lastPosition = candidates.length - 1;
    try {
      final BaseLlmConnection resolved = await pending;
      _rememberLiveOwner(request, candidates[startPosition]);
      return resolved;
    } catch (error) {
      if (startPosition == lastPosition || !_shouldFallBack(error)) {
        rethrow;
      }
      pristine?.restore(request);
    }

    for (int position = startPosition + 1; position < candidates.length; position++) {
      final int index = candidates[position];
      final BaseLlm delegate = _delegate(models[index]);
      final _RequestSnapshot? snapshot = position < lastPosition
          ? _RequestSnapshot.of(request)
          : null;
      request.model = delegate.model;
      try {
        final BaseLlmConnection resolved = await delegate.connect(request);
        _rememberLiveOwner(request, index);
        return resolved;
      } catch (error) {
        if (position == lastPosition || !_shouldFallBack(error)) {
          rethrow;
        }
        snapshot?.restore(request);
      }
    }
    throw StateError('No models available in FallbackModel to connect.');
  }
}
