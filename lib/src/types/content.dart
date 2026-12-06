/// Core multimodal content, part, and tool-call data models.
library;

import 'dart:typed_data';

/// JSON-compatible map type used across model and tool payloads.
typedef JsonMap = Map<String, dynamic>;

/// Inline binary payload attached to a [Part].
class InlineData {
  /// Creates inline binary data.
  InlineData({required this.mimeType, required this.data, this.displayName});

  /// MIME type for [data].
  String mimeType;

  /// Raw binary bytes.
  List<int> data;

  /// Optional display label.
  String? displayName;

  /// Returns a copy of this inline payload with optional overrides.
  InlineData copyWith({
    String? mimeType,
    List<int>? data,
    Object? displayName = _sentinel,
  }) {
    return InlineData(
      mimeType: mimeType ?? this.mimeType,
      data: data ?? List<int>.from(this.data),
      displayName: identical(displayName, _sentinel)
          ? this.displayName
          : displayName as String?,
    );
  }
}

/// File reference payload attached to a [Part].
class FileData {
  /// Creates file reference data.
  FileData({required this.fileUri, this.mimeType, this.displayName});

  /// URI for the remote or local file resource.
  String fileUri;

  /// Optional MIME type for the file.
  String? mimeType;

  /// Optional display label.
  String? displayName;

  /// Returns a copy of this file payload with optional overrides.
  FileData copyWith({
    String? fileUri,
    Object? mimeType = _sentinel,
    Object? displayName = _sentinel,
  }) {
    return FileData(
      fileUri: fileUri ?? this.fileUri,
      mimeType: identical(mimeType, _sentinel)
          ? this.mimeType
          : mimeType as String?,
      displayName: identical(displayName, _sentinel)
          ? this.displayName
          : displayName as String?,
    );
  }
}

/// Function-call payload emitted by model responses.
class FunctionCall {
  /// Creates a function-call payload.
  FunctionCall({
    required this.name,
    JsonMap? args,
    this.id,
    List<Map<String, Object?>>? partialArgs,
    this.willContinue,
  }) : args = args ?? <String, dynamic>{},
       partialArgs = partialArgs
           ?.map((Map<String, Object?> item) => Map<String, Object?>.from(item))
           .toList(growable: false);

  /// Function name requested by the model.
  String name;

  /// Function arguments payload.
  JsonMap args;

  /// Optional tool-call identifier.
  String? id;

  /// Optional partial argument deltas from streaming calls.
  List<Map<String, Object?>>? partialArgs;

  /// Whether additional streaming call chunks are expected.
  bool? willContinue;

  /// Returns a copy of this function-call payload.
  FunctionCall copyWith({
    String? name,
    JsonMap? args,
    Object? id = _sentinel,
    Object? partialArgs = _sentinel,
    Object? willContinue = _sentinel,
  }) {
    return FunctionCall(
      name: name ?? this.name,
      args: args ?? _deepCopyJsonMap(this.args),
      id: identical(id, _sentinel) ? this.id : id as String?,
      partialArgs: identical(partialArgs, _sentinel)
          ? this.partialArgs
                ?.map(
                  (Map<String, Object?> item) =>
                      _deepCopyObjectMap(item),
                )
                .toList(growable: false)
          : partialArgs as List<Map<String, Object?>>?,
      willContinue: identical(willContinue, _sentinel)
          ? this.willContinue
          : willContinue as bool?,
    );
  }
}

/// Controls when a function response should be scheduled and delivered during Live mode.
enum FunctionResponseScheduling {
  /// Delivered when model finishes speaking or is idle.
  whenIdle,

  /// Silently absorbed without prompting the model to speak.
  silent,

  /// Immediately interrupts the model output.
  interrupt,
}

/// Type of voice activity detected on the audio channel.
enum VoiceActivityType {
  /// Unspecified activity state.
  unspecified,

  /// Voice activity has started.
  activityStart,

  /// Voice activity has ended.
  activityEnd,
}

/// Voice activity event payload received from Live bidirectional stream.
class VoiceActivity {
  /// Creates a voice activity event.
  VoiceActivity({
    this.voiceActivityType = VoiceActivityType.unspecified,
    this.audioOffset,
  });

  /// The voice activity state.
  final VoiceActivityType voiceActivityType;

  /// Audio offset string or time representation (e.g. "1.5s").
  final String? audioOffset;

  /// Serializes to JSON.
  Map<String, dynamic> toJson() => <String, dynamic>{
    'voice_activity_type': voiceActivityType.name,
    if (audioOffset != null) 'audio_offset': audioOffset,
  };

  /// Deserializes from JSON.
  factory VoiceActivity.fromJson(Map<String, dynamic> json) {
    final String? typeStr =
        json['voice_activity_type'] as String? ??
        json['voiceActivityType'] as String?;
    VoiceActivityType parsedType = VoiceActivityType.unspecified;
    if (typeStr != null) {
      for (final VoiceActivityType val in VoiceActivityType.values) {
        if (val.name.toLowerCase() == typeStr.toLowerCase()) {
          parsedType = val;
          break;
        }
      }
    }
    return VoiceActivity(
      voiceActivityType: parsedType,
      audioOffset:
          json['audio_offset'] as String? ?? json['audioOffset'] as String?,
    );
  }

  /// Copies instance with optional overrides.
  VoiceActivity copyWith({
    VoiceActivityType? voiceActivityType,
    Object? audioOffset = _sentinel,
  }) {
    return VoiceActivity(
      voiceActivityType: voiceActivityType ?? this.voiceActivityType,
      audioOffset: identical(audioOffset, _sentinel)
          ? this.audioOffset
          : audioOffset as String?,
    );
  }
}

/// Function-response payload sent back to the model.
class FunctionResponse {
  /// Creates a function-response payload.
  FunctionResponse({
    required this.name,
    JsonMap? response,
    this.id,
    this.parts,
    this.scheduling,
  }) : response = response ?? <String, dynamic>{};

  /// Function name this response corresponds to.
  String name;

  /// Function response body.
  JsonMap response;

  /// Optional tool-call identifier.
  String? id;

  /// Optional media/multimodal parts associated with this function response.
  List<Part>? parts;

  /// Optional Live response scheduling behavior.
  FunctionResponseScheduling? scheduling;

  /// Returns a copy of this function-response payload.
  FunctionResponse copyWith({
    String? name,
    JsonMap? response,
    Object? id = _sentinel,
    Object? parts = _sentinel,
    Object? scheduling = _sentinel,
  }) {
    return FunctionResponse(
      name: name ?? this.name,
      response: response ?? _deepCopyJsonMap(this.response),
      id: identical(id, _sentinel) ? this.id : id as String?,
      parts: identical(parts, _sentinel)
          ? this.parts?.map((p) => p.copyWith()).toList()
          : parts as List<Part>?,
      scheduling: identical(scheduling, _sentinel)
          ? this.scheduling
          : scheduling as FunctionResponseScheduling?,
    );
  }
}

/// One multimodal content part within a [Content] turn.
class Part {
  /// Creates a content part.
  Part({
    this.text,
    this.thought = false,
    this.thoughtSignature,
    this.functionCall,
    this.functionResponse,
    this.inlineData,
    this.fileData,
    this.executableCode,
    this.codeExecutionResult,
    Map<String, Object?>? partMetadata,
  }) : partMetadata = partMetadata == null
           ? null
           : Map<String, Object?>.from(partMetadata);

  /// Creates a text [Part].
  factory Part.text(
    String text, {
    bool thought = false,
    List<int>? thoughtSignature,
    Map<String, Object?>? partMetadata,
  }) {
    return Part(
      text: text,
      thought: thought,
      thoughtSignature: thoughtSignature == null
          ? null
          : List<int>.from(thoughtSignature),
      partMetadata: partMetadata,
    );
  }

  /// Creates a function-call [Part].
  factory Part.fromFunctionCall({
    required String name,
    JsonMap? args,
    String? id,
    List<Map<String, Object?>>? partialArgs,
    bool? willContinue,
    List<int>? thoughtSignature,
    Map<String, Object?>? partMetadata,
  }) {
    return Part(
      functionCall: FunctionCall(
        name: name,
        args: args,
        id: id,
        partialArgs: partialArgs,
        willContinue: willContinue,
      ),
      thoughtSignature: thoughtSignature == null
          ? null
          : List<int>.from(thoughtSignature),
      partMetadata: partMetadata,
    );
  }

  /// Creates a function-response [Part].
  factory Part.fromFunctionResponse({
    required String name,
    JsonMap? response,
    String? id,
    List<Part>? parts,
    Map<String, Object?>? partMetadata,
  }) {
    return Part(
      functionResponse: FunctionResponse(
        name: name,
        response: response,
        id: id,
        parts: parts,
      ),
      partMetadata: partMetadata,
    );
  }

  /// Creates an inline-data [Part].
  factory Part.fromInlineData({
    required String mimeType,
    required List<int> data,
    String? displayName,
    Map<String, Object?>? partMetadata,
  }) {
    return Part(
      inlineData: InlineData(
        mimeType: mimeType,
        data: List<int>.from(data),
        displayName: displayName,
      ),
      partMetadata: partMetadata,
    );
  }

  /// Creates a file-data [Part].
  factory Part.fromFileData({
    required String fileUri,
    String? mimeType,
    String? displayName,
    Map<String, Object?>? partMetadata,
  }) {
    return Part(
      fileData: FileData(
        fileUri: fileUri,
        mimeType: mimeType,
        displayName: displayName,
      ),
      partMetadata: partMetadata,
    );
  }

  /// Optional plain text payload.
  String? text;

  /// Whether this part is model thought text.
  bool thought;

  /// Optional thought signature bytes for traceability.
  List<int>? thoughtSignature;

  /// Optional function-call payload.
  FunctionCall? functionCall;

  /// Optional function-response payload.
  FunctionResponse? functionResponse;

  /// Optional inline binary payload.
  InlineData? inlineData;

  /// Optional file reference payload.
  FileData? fileData;

  /// Optional executable code payload.
  Object? executableCode;

  /// Optional code execution result payload.
  Object? codeExecutionResult;

  /// Optional provider-specific metadata attached to this part.
  Map<String, Object?>? partMetadata;

  /// Whether this part contains non-empty text.
  bool get hasText => text != null && text!.isNotEmpty;

  /// Returns a copy of this part with optional overrides.
  Part copyWith({
    Object? text = _sentinel,
    bool? thought,
    Object? thoughtSignature = _sentinel,
    Object? functionCall = _sentinel,
    Object? functionResponse = _sentinel,
    Object? inlineData = _sentinel,
    Object? fileData = _sentinel,
    Object? executableCode = _sentinel,
    Object? codeExecutionResult = _sentinel,
    Object? partMetadata = _sentinel,
  }) {
    return Part(
      text: identical(text, _sentinel) ? this.text : text as String?,
      thought: thought ?? this.thought,
      thoughtSignature: identical(thoughtSignature, _sentinel)
          ? (this.thoughtSignature == null
                ? null
                : List<int>.from(this.thoughtSignature!))
          : thoughtSignature as List<int>?,
      functionCall: identical(functionCall, _sentinel)
          ? this.functionCall?.copyWith()
          : functionCall as FunctionCall?,
      functionResponse: identical(functionResponse, _sentinel)
          ? this.functionResponse?.copyWith()
          : functionResponse as FunctionResponse?,
      inlineData: identical(inlineData, _sentinel)
          ? this.inlineData?.copyWith()
          : inlineData as InlineData?,
      fileData: identical(fileData, _sentinel)
          ? this.fileData?.copyWith()
          : fileData as FileData?,
      executableCode: identical(executableCode, _sentinel)
          ? this.executableCode
          : executableCode,
      codeExecutionResult: identical(codeExecutionResult, _sentinel)
          ? this.codeExecutionResult
          : codeExecutionResult,
      partMetadata: identical(partMetadata, _sentinel)
          ? (this.partMetadata == null
                ? null
                : _deepCopyObjectMap(this.partMetadata!))
          : partMetadata as Map<String, Object?>?,
    );
  }
}

/// One conversation turn consisting of a role and [Part] list.
class Content {
  /// Creates conversation content.
  Content({this.role, List<Part>? parts}) : parts = parts ?? <Part>[];

  /// Creates a user-text content turn.
  factory Content.userText(String text) {
    return Content(role: 'user', parts: [Part.text(text)]);
  }

  /// Creates a model-text content turn.
  factory Content.modelText(String text) {
    return Content(role: 'model', parts: [Part.text(text)]);
  }

  /// Role for this turn, for example `user` or `model`.
  String? role;

  /// Parts included in this turn.
  List<Part> parts;

  /// Whether this content has no parts.
  bool get isEmpty => parts.isEmpty;

  /// Returns a copy of this content with optional overrides.
  Content copyWith({Object? role = _sentinel, List<Part>? parts}) {
    return Content(
      role: identical(role, _sentinel) ? this.role : role as String?,
      parts: parts ?? this.parts.map((part) => part.copyWith()).toList(),
    );
  }
}

JsonMap _deepCopyJsonMap(JsonMap source) {
  return <String, dynamic>{
    for (final MapEntry<String, dynamic> entry in source.entries)
      entry.key: _deepCopyValue(entry.value),
  };
}

Map<String, Object?> _deepCopyObjectMap(Map<String, Object?> source) {
  return <String, Object?>{
    for (final MapEntry<String, Object?> entry in source.entries)
      entry.key: _deepCopyValue(entry.value),
  };
}

Object? _deepCopyValue(Object? value) {
  if (value is Map<String, dynamic>) {
    return _deepCopyJsonMap(value);
  }
  if (value is Map<String, Object?>) {
    return _deepCopyObjectMap(value);
  }
  if (value is Map) {
    return <Object?, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        entry.key: _deepCopyValue(entry.value),
    };
  }
  if (value is Uint8List) {
    return Uint8List.fromList(value);
  }
  if (value is List<int>) {
    return List<int>.from(value);
  }
  if (value is List) {
    return value.map(_deepCopyValue).toList();
  }
  if (value is Part) {
    return value.copyWith();
  }
  if (value is Content) {
    return value.copyWith();
  }
  if (value is FunctionCall) {
    return value.copyWith();
  }
  if (value is FunctionResponse) {
    return value.copyWith();
  }
  if (value is InlineData) {
    return value.copyWith();
  }
  if (value is FileData) {
    return value.copyWith();
  }
  return value;
}

const Object _sentinel = Object();
