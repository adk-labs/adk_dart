/// Pure-Dart WebSocket `GeminiLiveSession` implementation for Gemini Live API.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../types/content.dart';
import '../utils/variant_utils.dart';
import '_gemini_live_ws.dart';
import 'base_llm_connection.dart';
import 'gemini_llm_connection.dart';
import 'llm_request.dart';

/// Pure-Dart WebSocket transport implementing [GeminiLiveSession] against the
/// Gemini Multimodal Live API (`BidiGenerateContent`).
class GeminiWebSocketLiveSession implements GeminiLiveSession {
  /// Creates a WebSocket live session targeting [endpoint].
  GeminiWebSocketLiveSession({
    required this.endpoint,
    required LlmRequest initialRequest,
    this.apiBackend = GoogleLLMVariant.geminiApi,
    this.project,
    this.location,
    Map<String, String>? headers,
    GeminiWebSocketConnector? webSocketConnector,
    this.setupTimeout = const Duration(seconds: 30),
  }) : _initialRequest = initialRequest.sanitizedForModelCall(),
       _headers = headers == null ? null : Map<String, String>.from(headers),
       _webSocketConnector = webSocketConnector ?? connectGeminiWebSocket;

  /// Target WebSocket endpoint URI (`wss://...` or `ws://...`).
  final Uri endpoint;

  /// Backend variant (`geminiApi` or `vertexAi`).
  final GoogleLLMVariant apiBackend;

  /// Optional Google Cloud project ID for Vertex AI model resource paths.
  final String? project;

  /// Optional Google Cloud location for Vertex AI model resource paths.
  final String? location;

  /// Timeout waiting for `setupComplete` after sending the initial setup frame.
  final Duration setupTimeout;

  final LlmRequest _initialRequest;
  final Map<String, String>? _headers;
  final GeminiWebSocketConnector _webSocketConnector;

  final StreamController<GeminiLiveSessionMessage> _messages =
      StreamController<GeminiLiveSessionMessage>.broadcast();

  GeminiWebSocketChannel? _channel;
  StreamSubscription<Object?>? _socketSubscription;
  Future<void>? _connectFuture;
  Completer<void>? _setupCompleter;
  String? _liveSessionId;
  bool _closed = false;

  @override
  String? get liveSessionId => _liveSessionId;

  /// Builds the Gemini Live API WebSocket endpoint URI for [apiBackend].
  static Uri buildEndpoint({
    required GoogleLLMVariant apiBackend,
    String? apiKey,
    String? apiVersion,
    String? baseUrl,
    String? project,
    String? location,
  }) {
    final String resolvedVersion = (apiVersion != null && apiVersion.isNotEmpty)
        ? apiVersion
        : (apiBackend == GoogleLLMVariant.vertexAi ? 'v1beta1' : 'v1beta');

    final String path = apiBackend == GoogleLLMVariant.vertexAi
        ? '/ws/google.cloud.aiplatform.$resolvedVersion.LlmBidiService/BidiGenerateContent'
        : '/ws/google.ai.generativelanguage.$resolvedVersion.GenerativeService.BidiGenerateContent';

    if (baseUrl != null && baseUrl.trim().isNotEmpty) {
      final Uri parsed = Uri.parse(baseUrl.trim());
      final String wsScheme = switch (parsed.scheme) {
        'http' || 'ws' => 'ws',
        _ => 'wss',
      };
      final Map<String, String> query = <String, String>{
        ...parsed.queryParameters,
        if (apiBackend == GoogleLLMVariant.geminiApi &&
            apiKey != null &&
            apiKey.isNotEmpty)
          'key': apiKey,
      };
      final String basePath = parsed.path.endsWith('/')
          ? parsed.path.substring(0, parsed.path.length - 1)
          : parsed.path;
      return Uri(
        scheme: wsScheme,
        host: parsed.host,
        port: parsed.hasPort ? parsed.port : null,
        path: basePath.isEmpty ? path : '$basePath$path',
        queryParameters: query.isEmpty ? null : query,
      );
    }

    final String host = apiBackend == GoogleLLMVariant.vertexAi
        ? '${(location != null && location.isNotEmpty) ? location : 'us-central1'}-aiplatform.googleapis.com'
        : 'generativelanguage.googleapis.com';

    final Map<String, String> query = <String, String>{
      if (apiBackend == GoogleLLMVariant.geminiApi &&
          apiKey != null &&
          apiKey.isNotEmpty)
        'key': apiKey,
    };

    return Uri(
      scheme: 'wss',
      host: host,
      path: path,
      queryParameters: query.isEmpty ? null : query,
    );
  }

  /// Builds the initial `BidiGenerateContentSetup` JSON payload from [request].
  static Map<String, Object?> buildSetupPayload(
    LlmRequest request, {
    GoogleLLMVariant apiBackend = GoogleLLMVariant.geminiApi,
    String? project,
    String? location,
  }) {
    final String rawModel = (request.model ?? '').trim();
    final String formattedModel = _formatModelResource(
      rawModel,
      apiBackend: apiBackend,
      project: project,
      location: location,
    );

    final LiveConnectConfig liveCfg = request.liveConnectConfig;
    final GenerateContentConfig genCfg = request.config;

    final Map<String, Object?> generationConfig = <String, Object?>{
      if (genCfg.temperature != null) 'temperature': genCfg.temperature,
      if (genCfg.topP != null) 'topP': genCfg.topP,
      if (genCfg.topK != null) 'topK': genCfg.topK,
      if (genCfg.maxOutputTokens != null)
        'maxOutputTokens': genCfg.maxOutputTokens,
      if (liveCfg.responseModalities != null &&
          liveCfg.responseModalities!.isNotEmpty)
        'responseModalities': List<String>.from(liveCfg.responseModalities!),
      if (liveCfg.speechConfig != null) 'speechConfig': liveCfg.speechConfig,
      if (liveCfg.thinkingConfig != null)
        'thinkingConfig': liveCfg.thinkingConfig,
    };

    final Object? sysInstructionObj =
        liveCfg.systemInstruction ??
        (genCfg.systemInstruction != null &&
                genCfg.systemInstruction!.isNotEmpty
            ? Content(
                role: 'system',
                parts: <Part>[Part.text(genCfg.systemInstruction!)],
              )
            : null);

    final List<ToolDeclaration>? toolDecls = liveCfg.tools ?? genCfg.tools;
    final List<Map<String, Object?>> serializedTools = toolDecls == null
        ? const <Map<String, Object?>>[]
        : toolDecls
              .map(_serializeToolDeclaration)
              .where((Map<String, Object?> t) => t.isNotEmpty)
              .toList(growable: false);

    final Map<String, Object?> setup = <String, Object?>{
      if (formattedModel.isNotEmpty) 'model': formattedModel,
      if (generationConfig.isNotEmpty) 'generationConfig': generationConfig,
      if (sysInstructionObj != null)
        'systemInstruction': _serializeSystemInstruction(sysInstructionObj),
      if (serializedTools.isNotEmpty) 'tools': serializedTools,
      if (liveCfg.realtimeInputConfig != null)
        'realtimeInputConfig': liveCfg.realtimeInputConfig,
      if (liveCfg.inputAudioTranscription != null)
        'inputAudioTranscription': liveCfg.inputAudioTranscription,
      if (liveCfg.outputAudioTranscription != null)
        'outputAudioTranscription': liveCfg.outputAudioTranscription,
      if (liveCfg.sessionResumption != null)
        'sessionResumption': liveCfg.sessionResumption,
      if (liveCfg.contextWindowCompression != null)
        'contextWindowCompression': liveCfg.contextWindowCompression,
      if (liveCfg.proactivity != null) 'proactivity': liveCfg.proactivity,
      if (liveCfg.enableAffectiveDialog != null)
        'enableAffectiveDialog': liveCfg.enableAffectiveDialog,
      if (liveCfg.explicitVadSignal != null)
        'explicitVadSignal': liveCfg.explicitVadSignal,
      if (liveCfg.safetySettings != null)
        'safetySettings': liveCfg.safetySettings,
    };

    return <String, Object?>{'setup': setup};
  }

  /// Parses an incoming WebSocket JSON frame into [GeminiLiveSessionMessage].
  ///
  /// Returns `null` for control-only frames (such as `setupComplete`).
  static GeminiLiveSessionMessage? parseServerMessage(
    Map<String, Object?> json,
  ) {
    final Object? rawUsage = json['usageMetadata'];
    final GeminiUsageMetadata? usageMetadata = rawUsage is Map
        ? _parseUsageMetadata(_asStringMap(rawUsage))
        : null;

    final Object? rawServerContent = json['serverContent'];
    final GeminiServerContentPayload? serverContent = rawServerContent is Map
        ? _parseServerContent(_asStringMap(rawServerContent))
        : null;

    final Object? rawToolCall = json['toolCall'];
    final GeminiToolCallPayload? toolCall = rawToolCall is Map
        ? _parseToolCall(_asStringMap(rawToolCall))
        : null;

    final Object? sessionResumptionUpdate = json['sessionResumptionUpdate'];
    final Object? goAway = json['goAway'];

    final Object? rawVoiceActivity = json['voiceActivity'];
    final VoiceActivity? voiceActivity = rawVoiceActivity is Map
        ? VoiceActivity.fromJson(
            _asStringMap(rawVoiceActivity).cast<String, dynamic>(),
          )
        : null;

    if (usageMetadata == null &&
        serverContent == null &&
        toolCall == null &&
        sessionResumptionUpdate == null &&
        goAway == null &&
        voiceActivity == null) {
      return null;
    }

    return GeminiLiveSessionMessage(
      usageMetadata: usageMetadata,
      serverContent: serverContent,
      toolCall: toolCall,
      sessionResumptionUpdate: sessionResumptionUpdate,
      goAway: goAway,
      voiceActivity: voiceActivity,
    );
  }

  Future<void> _ensureConnected() async {
    if (_closed) {
      throw StateError('GeminiWebSocketLiveSession is already closed.');
    }
    if (_connectFuture != null) {
      return _connectFuture;
    }
    final Completer<void> lock = Completer<void>();
    _connectFuture = lock.future;
    try {
      final GeminiWebSocketChannel channel = await _webSocketConnector(
        endpoint,
        headers: _headers,
      );
      if (_closed) {
        await channel.close();
        lock.complete();
        return;
      }
      _channel = channel;
      final Completer<void> setupCompleter = Completer<void>();
      _setupCompleter = setupCompleter;

      _socketSubscription = channel.stream.listen(
        _handleSocketFrame,
        onError: (Object error, StackTrace stackTrace) {
          if (!setupCompleter.isCompleted) {
            setupCompleter.completeError(error, stackTrace);
          }
          if (!_closed && !_messages.isClosed) {
            _messages.addError(error, stackTrace);
          }
        },
        onDone: () {
          if (!setupCompleter.isCompleted) {
            setupCompleter.completeError(
              StateError(
                'WebSocket closed before setupComplete was received from Gemini Live API.',
              ),
            );
          }
          if (!_closed && !_messages.isClosed) {
            _messages.close();
          }
        },
        cancelOnError: false,
      );

      final Map<String, Object?> setupPayload = buildSetupPayload(
        _initialRequest,
        apiBackend: apiBackend,
        project: project,
        location: location,
      );
      channel.sendText(jsonEncode(setupPayload));

      await setupCompleter.future.timeout(setupTimeout);
      lock.complete();
    } catch (error, stackTrace) {
      _connectFuture = null;
      if (!lock.isCompleted) {
        lock.completeError(error, stackTrace);
      }
      rethrow;
    }
  }

  void _handleSocketFrame(Object? raw) {
    final String? text = switch (raw) {
      String value => value,
      List<int> bytes => utf8.decode(bytes),
      _ => null,
    };
    if (text == null || text.trim().isEmpty) {
      return;
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return;
    }
    if (decoded is! Map) {
      return;
    }

    final Map<String, Object?> map = _asStringMap(decoded);

    if (map.containsKey('setupComplete')) {
      final Object? setupComplete = map['setupComplete'];
      if (setupComplete is Map) {
        final Object? sessionId =
            setupComplete['sessionId'] ?? setupComplete['session_id'];
        if (sessionId is String && sessionId.isNotEmpty) {
          _liveSessionId = sessionId;
        }
      }
      if (_setupCompleter != null && !_setupCompleter!.isCompleted) {
        _setupCompleter!.complete();
      }
    }

    if (map.containsKey('error')) {
      final Object? err = map['error'];
      final StateError stateError = StateError('Gemini Live API error: $err');
      if (_setupCompleter != null && !_setupCompleter!.isCompleted) {
        _setupCompleter!.completeError(stateError);
      }
      if (!_closed && !_messages.isClosed) {
        _messages.addError(stateError);
      }
      return;
    }

    final GeminiLiveSessionMessage? parsed = parseServerMessage(map);
    if (parsed != null && !_closed && !_messages.isClosed) {
      _messages.add(parsed);
    }
  }

  @override
  Future<void> sendContent({
    required List<Content> turns,
    required bool turnComplete,
  }) async {
    await _ensureConnected();
    final Map<String, Object?> frame = <String, Object?>{
      'clientContent': <String, Object?>{
        'turns': turns.map(_serializeContent).toList(growable: false),
        'turnComplete': turnComplete,
      },
    };
    _channel?.sendText(jsonEncode(frame));
  }

  @override
  Future<void> sendToolResponses({
    required List<FunctionResponse> functionResponses,
  }) async {
    await _ensureConnected();
    final Map<String, Object?> frame = <String, Object?>{
      'toolResponse': <String, Object?>{
        'functionResponses': functionResponses
            .map(_serializeFunctionResponse)
            .toList(growable: false),
      },
    };
    _channel?.sendText(jsonEncode(frame));
  }

  @override
  Future<void> sendRealtimeInput({required RealtimeBlob blob}) async {
    await _ensureConnected();
    final Map<String, Object?> frame = <String, Object?>{
      'realtimeInput': <String, Object?>{
        'mediaChunks': <Map<String, Object?>>[
          <String, Object?>{
            'mimeType': blob.mimeType,
            'data': base64Encode(blob.data),
          },
        ],
      },
    };
    _channel?.sendText(jsonEncode(frame));
  }

  @override
  Future<void> sendRealtimeAudio({required RealtimeBlob blob}) async {
    await _ensureConnected();
    final Map<String, Object?> frame = <String, Object?>{
      'realtimeInput': <String, Object?>{
        'audio': <String, Object?>{
          'mimeType': blob.mimeType,
          'data': base64Encode(blob.data),
        },
      },
    };
    _channel?.sendText(jsonEncode(frame));
  }

  @override
  Future<void> sendRealtimeVideo({required RealtimeBlob blob}) async {
    await _ensureConnected();
    final Map<String, Object?> frame = <String, Object?>{
      'realtimeInput': <String, Object?>{
        'video': <String, Object?>{
          'mimeType': blob.mimeType,
          'data': base64Encode(blob.data),
        },
      },
    };
    _channel?.sendText(jsonEncode(frame));
  }

  @override
  Future<void> sendActivityStart() async {
    await _ensureConnected();
    _channel?.sendText(
      jsonEncode(<String, Object?>{
        'realtimeInput': <String, Object?>{
          'activityStart': <String, Object?>{},
        },
      }),
    );
  }

  @override
  Future<void> sendActivityEnd() async {
    await _ensureConnected();
    _channel?.sendText(
      jsonEncode(<String, Object?>{
        'realtimeInput': <String, Object?>{
          'activityEnd': <String, Object?>{},
        },
      }),
    );
  }

  @override
  Future<void> sendContextUpdate({
    Content? systemInstruction,
    List<ToolDeclaration>? tools,
  }) async {
    await _ensureConnected();
    final Map<String, Object?> setup = <String, Object?>{
      if (systemInstruction != null)
        'systemInstruction': _serializeContent(systemInstruction),
      if (tools != null)
        'tools': tools
            .map(_serializeToolDeclaration)
            .where((Map<String, Object?> t) => t.isNotEmpty)
            .toList(growable: false),
    };
    if (setup.isEmpty) {
      return;
    }
    _channel?.sendText(jsonEncode(<String, Object?>{'setup': setup}));
  }

  @override
  Stream<GeminiLiveSessionMessage> receive() {
    if (!_closed && _connectFuture == null) {
      unawaited(
        _ensureConnected().catchError((Object error, StackTrace stackTrace) {
          if (!_closed && !_messages.isClosed) {
            _messages.addError(error, stackTrace);
          }
        }),
      );
    }
    return _messages.stream;
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _socketSubscription?.cancel();
    _socketSubscription = null;
    await _channel?.close();
    _channel = null;
    if (!_messages.isClosed) {
      await _messages.close();
    }
  }
}

String _formatModelResource(
  String rawModel, {
  required GoogleLLMVariant apiBackend,
  String? project,
  String? location,
}) {
  if (rawModel.isEmpty) {
    return rawModel;
  }
  if (apiBackend == GoogleLLMVariant.vertexAi) {
    if (rawModel.startsWith('projects/') || rawModel.startsWith('models/')) {
      return rawModel;
    }
    if (project != null && project.isNotEmpty) {
      final String loc = (location != null && location.isNotEmpty)
          ? location
          : 'us-central1';
      return 'projects/$project/locations/$loc/publishers/google/models/$rawModel';
    }
    return 'models/$rawModel';
  }
  if (rawModel.startsWith('models/') || rawModel.startsWith('projects/')) {
    return rawModel;
  }
  return 'models/$rawModel';
}

Object _serializeSystemInstruction(Object systemInstruction) {
  if (systemInstruction is Content) {
    return _serializeContent(systemInstruction);
  }
  if (systemInstruction is String) {
    return <String, Object?>{
      'role': 'system',
      'parts': <Map<String, Object?>>[
        <String, Object?>{'text': systemInstruction},
      ],
    };
  }
  return systemInstruction;
}

Map<String, Object?> _serializeContent(Content content) {
  return <String, Object?>{
    if (content.role != null && content.role!.isNotEmpty) 'role': content.role,
    'parts': content.parts.map(_serializePart).toList(growable: false),
  };
}

Map<String, Object?> _serializePart(Part part) {
  final Map<String, Object?> map = <String, Object?>{};
  if (part.text != null) {
    map['text'] = part.text;
  }
  if (part.thought) {
    map['thought'] = true;
  }
  if (part.thoughtSignature != null) {
    map['thoughtSignature'] = base64Encode(part.thoughtSignature!);
  }
  if (part.inlineData != null) {
    map['inlineData'] = <String, Object?>{
      'mimeType': part.inlineData!.mimeType,
      'data': base64Encode(part.inlineData!.data),
    };
  }
  if (part.fileData != null) {
    map['fileData'] = <String, Object?>{
      'fileUri': part.fileData!.fileUri,
      if (part.fileData!.mimeType != null) 'mimeType': part.fileData!.mimeType,
    };
  }
  if (part.functionCall != null) {
    map['functionCall'] = <String, Object?>{
      'name': part.functionCall!.name,
      'args': part.functionCall!.args,
      if (part.functionCall!.id != null) 'id': part.functionCall!.id,
    };
  }
  if (part.functionResponse != null) {
    map['functionResponse'] = _serializeFunctionResponse(
      part.functionResponse!,
    );
  }
  return map;
}

Map<String, Object?> _serializeFunctionResponse(FunctionResponse response) {
  return <String, Object?>{
    if (response.id != null) 'id': response.id,
    'name': response.name,
    'response': response.response,
    if (response.scheduling != null) 'scheduling': response.scheduling!.name,
  };
}

Map<String, Object?> _serializeToolDeclaration(ToolDeclaration tool) {
  final Map<String, Object?> out = <String, Object?>{};
  if (tool.functionDeclarations.isNotEmpty) {
    out['functionDeclarations'] = tool.functionDeclarations
        .map(
          (FunctionDeclaration fn) => <String, Object?>{
            'name': fn.name,
            if (fn.description.isNotEmpty) 'description': fn.description,
            if (fn.parameters.isNotEmpty) 'parameters': fn.parameters,
          },
        )
        .toList(growable: false);
  }
  if (tool.googleSearch != null) {
    out['googleSearch'] = tool.googleSearch;
  }
  if (tool.codeExecution != null) {
    out['codeExecution'] = tool.codeExecution;
  }
  if (tool.urlContext != null) {
    out['urlContext'] = tool.urlContext;
  }
  if (tool.googleMaps != null) {
    out['googleMaps'] = tool.googleMaps;
  }
  if (tool.googleSearchRetrieval != null) {
    out['googleSearchRetrieval'] = tool.googleSearchRetrieval;
  }
  return out;
}

GeminiUsageMetadata _parseUsageMetadata(Map<String, Object?> json) {
  int? asInt(String camel, String snake) =>
      ((json[camel] ?? json[snake]) as num?)?.toInt();
  return GeminiUsageMetadata(
    promptTokenCount: asInt('promptTokenCount', 'prompt_token_count'),
    initialPromptTokenCount: asInt(
      'initialPromptTokenCount',
      'initial_prompt_token_count',
    ),
    cachedContentTokenCount: asInt(
      'cachedContentTokenCount',
      'cached_content_token_count',
    ),
    candidatesTokenCount: asInt(
      'candidatesTokenCount',
      'candidates_token_count',
    ),
    totalTokenCount: asInt('totalTokenCount', 'total_token_count'),
    thoughtsTokenCount: asInt('thoughtsTokenCount', 'thoughts_token_count'),
    toolUsePromptTokenCount: asInt(
      'toolUsePromptTokenCount',
      'tool_use_prompt_token_count',
    ),
    promptTokensDetails:
        json['promptTokensDetails'] ?? json['prompt_tokens_details'],
    cacheTokensDetails:
        json['cacheTokensDetails'] ?? json['cache_tokens_details'],
    candidatesTokensDetails:
        json['candidatesTokensDetails'] ?? json['candidates_tokens_details'],
    toolUsePromptTokensDetails:
        json['toolUsePromptTokensDetails'] ??
        json['tool_use_prompt_tokens_details'],
    trafficType: (json['trafficType'] ?? json['traffic_type']) as String?,
  );
}

GeminiServerContentPayload _parseServerContent(Map<String, Object?> json) {
  final Object? rawModelTurn = json['modelTurn'] ?? json['model_turn'];
  final Content? modelTurn = rawModelTurn is Map
      ? _parseContent(_asStringMap(rawModelTurn))
      : null;

  final Object? rawInputTrans =
      json['inputTranscription'] ?? json['input_transcription'];
  final GeminiTranscriptionEvent? inputTranscription = rawInputTrans is Map
      ? _parseTranscription(_asStringMap(rawInputTrans))
      : null;

  final Object? rawOutputTrans =
      json['outputTranscription'] ?? json['output_transcription'];
  final GeminiTranscriptionEvent? outputTranscription = rawOutputTrans is Map
      ? _parseTranscription(_asStringMap(rawOutputTrans))
      : null;

  return GeminiServerContentPayload(
    modelTurn: modelTurn,
    groundingMetadata:
        json['groundingMetadata'] ?? json['grounding_metadata'],
    interrupted: json['interrupted'] == true,
    turnComplete: (json['turnComplete'] ?? json['turn_complete']) == true,
    generationComplete:
        (json['generationComplete'] ?? json['generation_complete']) == true,
    turnCompleteReason:
        (json['turnCompleteReason'] ?? json['turn_complete_reason']) as String?,
    interactionStatus:
        (json['interactionStatus'] ?? json['interaction_status']) as String?,
    inputTranscription: inputTranscription,
    outputTranscription: outputTranscription,
  );
}

GeminiTranscriptionEvent _parseTranscription(Map<String, Object?> json) {
  return GeminiTranscriptionEvent(
    text: json['text'] as String?,
    finished: json['finished'] == true,
  );
}

GeminiToolCallPayload _parseToolCall(Map<String, Object?> json) {
  final Object? rawCalls = json['functionCalls'] ?? json['function_calls'];
  final List<FunctionCall> calls = <FunctionCall>[];
  if (rawCalls is List) {
    for (final Object? item in rawCalls) {
      if (item is Map) {
        calls.add(_parseFunctionCall(_asStringMap(item)));
      }
    }
  }
  return GeminiToolCallPayload(functionCalls: calls);
}

Content _parseContent(Map<String, Object?> json) {
  final String? role = json['role'] as String?;
  final Object? rawParts = json['parts'];
  final List<Part> parts = <Part>[];
  if (rawParts is List) {
    for (final Object? rawPart in rawParts) {
      if (rawPart is Map) {
        parts.add(_parsePart(_asStringMap(rawPart)));
      }
    }
  }
  return Content(role: role, parts: parts);
}

Part _parsePart(Map<String, Object?> json) {
  final bool thought = json['thought'] == true;
  final Object? rawThoughtSig =
      json['thoughtSignature'] ?? json['thought_signature'];
  List<int>? thoughtSignature;
  if (rawThoughtSig is String && rawThoughtSig.isNotEmpty) {
    thoughtSignature = base64Decode(rawThoughtSig);
  } else if (rawThoughtSig is List) {
    thoughtSignature = rawThoughtSig.whereType<num>().map((n) => n.toInt()).toList();
  }

  final Object? rawInlineData = json['inlineData'] ?? json['inline_data'];
  InlineData? inlineData;
  if (rawInlineData is Map) {
    final Map<String, Object?> inlineMap = _asStringMap(rawInlineData);
    final String mimeType =
        (inlineMap['mimeType'] ?? inlineMap['mime_type']) as String? ??
        'application/octet-stream';
    final Object? rawData = inlineMap['data'];
    final List<int> bytes = rawData is String
        ? base64Decode(rawData)
        : (rawData is List
              ? rawData.whereType<num>().map((n) => n.toInt()).toList()
              : const <int>[]);
    inlineData = InlineData(mimeType: mimeType, data: bytes);
  }

  final Object? rawFileData = json['fileData'] ?? json['file_data'];
  FileData? fileData;
  if (rawFileData is Map) {
    final Map<String, Object?> fileMap = _asStringMap(rawFileData);
    fileData = FileData(
      fileUri: (fileMap['fileUri'] ?? fileMap['file_uri']) as String? ?? '',
      mimeType: (fileMap['mimeType'] ?? fileMap['mime_type']) as String?,
    );
  }

  final Object? rawFnCall = json['functionCall'] ?? json['function_call'];
  final FunctionCall? functionCall = rawFnCall is Map
      ? _parseFunctionCall(_asStringMap(rawFnCall))
      : null;

  final Object? rawFnResp =
      json['functionResponse'] ?? json['function_response'];
  FunctionResponse? functionResponse;
  if (rawFnResp is Map) {
    final Map<String, Object?> respMap = _asStringMap(rawFnResp);
    final Object? payload = respMap['response'];
    functionResponse = FunctionResponse(
      id: respMap['id'] as String?,
      name: respMap['name'] as String? ?? '',
      response: payload is Map
          ? _asStringMap(payload).cast<String, dynamic>()
          : <String, dynamic>{},
    );
  }

  return Part(
    text: json['text'] as String?,
    thought: thought,
    thoughtSignature: thoughtSignature == null
        ? null
        : Uint8List.fromList(thoughtSignature),
    inlineData: inlineData,
    fileData: fileData,
    functionCall: functionCall,
    functionResponse: functionResponse,
    executableCode: json['executableCode'] ?? json['executable_code'],
    codeExecutionResult:
        json['codeExecutionResult'] ?? json['code_execution_result'],
  );
}

FunctionCall _parseFunctionCall(Map<String, Object?> json) {
  final Object? rawArgs = json['args'];
  final Map<String, dynamic> args = rawArgs is Map
      ? _asStringMap(rawArgs).cast<String, dynamic>()
      : <String, dynamic>{};
  return FunctionCall(
    id: json['id'] as String?,
    name: json['name'] as String? ?? '',
    args: args,
  );
}

Map<String, Object?> _asStringMap(Map<Object?, Object?> source) {
  return source.map(
    (Object? key, Object? value) => MapEntry<String, Object?>('$key', value),
  );
}
