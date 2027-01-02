/// Converters between A2A parts and GenAI [Part] values.
library;

import 'dart:convert';
import 'dart:developer' as developer;

import '../../types/content.dart';
import '../../utils/variant_utils.dart';
import '../protocol.dart';
import 'file_uri_policy.dart';
import 'utils.dart';

/// Metadata key for encoded A2A data-part type.
const String a2aDataPartMetadataTypeKey = 'type';

/// Metadata key marking long-running tool calls.
const String a2aDataPartMetadataIsLongRunningKey = 'is_long_running';

/// Metadata type value for function-call payloads.
const String a2aDataPartMetadataTypeFunctionCall = 'function_call';

/// Metadata type value for function-response payloads.
const String a2aDataPartMetadataTypeFunctionResponse = 'function_response';

/// Metadata type value for code-execution result payloads.
const String a2aDataPartMetadataTypeCodeExecutionResult =
    'code_execution_result';

/// Metadata type value for executable-code payloads.
const String a2aDataPartMetadataTypeExecutableCode = 'executable_code';

/// Metadata type value for server-side tool-call payloads.
const String a2aDataPartMetadataTypeToolCall = 'tool_call';

/// Metadata type value for server-side tool-response payloads.
const String a2aDataPartMetadataTypeToolResponse = 'tool_response';

/// Mime type used for encoded fallback data-part payloads.
const String a2aDataPartTextMimeType = 'text/plain';

/// Start tag for encoded fallback data-part payloads.
final List<int> a2aDataPartStartTag = utf8.encode('<a2a_datapart_json>');

/// End tag for encoded fallback data-part payloads.
final List<int> a2aDataPartEndTag = utf8.encode('</a2a_datapart_json>');

/// Converter signature from [A2aPart] to GenAI part unions.
typedef A2APartToGenAIPartConverter = Object? Function(A2aPart part);

/// Converter signature from GenAI [Part] to A2A part unions.
typedef GenAIPartToA2APartConverter = Object? Function(Part part);

const int _maxPlaceholderValueLength = 128;
const List<String> _loggedUriSchemes = <String>[
  'gs',
  'https',
  'http',
  'file',
  'data',
  'ftp',
  's3',
];
const String _fileUriPlaceholderPrefix = '[A2A file reference not loaded:';

/// Whether [part] is the placeholder text that replaced a blocked file URI.
bool isFileUriPlaceholder(Part part) {
  final String? text = part.text;
  return text != null && text.startsWith(_fileUriPlaceholderPrefix);
}

String _sanitizeForPlaceholder(String? value) {
  if (value == null || value.isEmpty) {
    return '';
  }
  final StringBuffer buffer = StringBuffer();
  for (int i = 0; i < value.length; i += 1) {
    final int code = value.codeUnitAt(i);
    if (code < 0x20 ||
        (code >= 0x7F && code <= 0x9F) ||
        code == 0x2028 ||
        code == 0x2029) {
      buffer.write(' ');
    } else if (code != 0x22 /* " */ && code != 0x5C /* \ */) {
      buffer.writeCharCode(code);
    }
  }
  final String sanitized = buffer.toString().trim();
  if (sanitized.length <= _maxPlaceholderValueLength) {
    return sanitized;
  }
  return sanitized.substring(0, _maxPlaceholderValueLength);
}

String _uriScheme(String? uri) {
  if (uri == null) {
    return 'none';
  }
  final String lowerUri = uri.toLowerCase();
  for (final String scheme in _loggedUriSchemes) {
    if (lowerUri.startsWith('$scheme:')) {
      return scheme;
    }
  }
  return 'other';
}

Part? _disallowedFilePart({
  required String uri,
  required String? name,
  required String? mimeType,
  required Map<String, Object?>? partMetadata,
  required DisallowedAction action,
}) {
  developer.log(
    'A2A file URI not allowed by the file URI policy '
    '(scheme: ${_uriScheme(uri)}); action: ${action.value}',
    name: 'adk_dart.a2a_part_converter',
  );
  if (action == DisallowedAction.placeholder) {
    final String text =
        '$_fileUriPlaceholderPrefix'
        ' name="${_sanitizeForPlaceholder(name)}",'
        ' mime="${_sanitizeForPlaceholder(mimeType)}"]';
    return Part.text(text, partMetadata: partMetadata);
  }
  if (action == DisallowedAction.drop) {
    return null;
  }
  throw DisallowedFileUriError();
}

List<Part>? _parseFunctionResponseParts(Object? rawParts) {
  if (rawParts is! List) {
    return null;
  }
  final List<Part> parsed = <Part>[];
  for (final Object? item in rawParts) {
    if (item is Part) {
      parsed.add(item);
      continue;
    }
    if (item is! Map) {
      continue;
    }
    final Map<String, Object?> map = _asMapObject(item);
    final Object? rawFileData = map['file_data'] ?? map['fileData'];
    if (rawFileData is Map) {
      final Map<String, Object?> fd = _asMapObject(rawFileData);
      final String? fileUri = (fd['file_uri'] ?? fd['fileUri']) as String?;
      if (fileUri != null) {
        parsed.add(
          Part.fromFileData(
            fileUri: fileUri,
            mimeType: (fd['mime_type'] ?? fd['mimeType']) as String?,
            displayName: (fd['display_name'] ?? fd['displayName']) as String?,
          ),
        );
      }
      continue;
    }
    final Object? rawInlineData = map['inline_data'] ?? map['inlineData'];
    if (rawInlineData is Map) {
      final Map<String, Object?> inline = _asMapObject(rawInlineData);
      final Object? rawBytes = inline['data'];
      List<int> bytes = const <int>[];
      if (rawBytes is List<int>) {
        bytes = rawBytes;
      } else if (rawBytes is String) {
        try {
          bytes = base64Decode(rawBytes);
        } catch (_) {
          bytes = utf8.encode(rawBytes);
        }
      }
      parsed.add(
        Part.fromInlineData(
          mimeType:
              (inline['mime_type'] ?? inline['mimeType']) as String? ??
              'application/octet-stream',
          data: bytes,
          displayName:
              (inline['display_name'] ?? inline['displayName']) as String?,
        ),
      );
      continue;
    }
    final Object? text = map['text'];
    if (text is String) {
      parsed.add(Part.text(text));
    }
  }
  return parsed.isEmpty ? null : parsed;
}

List<Part>? _filterFunctionResponseParts(
  List<Part>? parts,
  FileUriPolicy policy,
) {
  if (parts == null || parts.isEmpty) {
    return parts;
  }
  final List<Part> kept = <Part>[];
  bool changed = false;
  for (final Part responsePart in parts) {
    final FileData? fileData = responsePart.fileData;
    if (fileData != null) {
      final FileUriContext ctx = FileUriContext(
        uri: fileData.fileUri,
        mimeType: fileData.mimeType,
        name: fileData.displayName,
      );
      if (!policy.isAllowed(ctx)) {
        developer.log(
          'A2A file URI not allowed by the file URI policy '
          '(scheme: ${_uriScheme(fileData.fileUri)}); '
          'action: ${policy.onDisallowed.value}',
          name: 'adk_dart.a2a_part_converter',
        );
        if (policy.onDisallowed == DisallowedAction.reject) {
          throw DisallowedFileUriError();
        }
        changed = true;
        continue;
      }
    }
    kept.add(responsePart);
  }
  if (!changed) {
    return parts;
  }
  return kept.isEmpty ? null : kept;
}

/// Converts an [A2aPart] into one or more GenAI [Part] payloads.
///
/// When [fileUriPolicy] is omitted, [defaultFileUriPolicy] applies and
/// replaces file URIs with a sanitized text placeholder.
Object? convertA2aPartToGenaiPart(
  A2aPart a2aPart, {
  FileUriPolicy? fileUriPolicy,
}) {
  final FileUriPolicy policy = fileUriPolicy ?? defaultFileUriPolicy;
  final A2aPartRoot root = a2aPart.root;

  if (root is A2aTextPart) {
    final Object? rawThought = root.metadata[getAdkMetadataKey('thought')];
    final List<int>? thoughtSignature = _parseThoughtSignature(
      root.metadata[getAdkMetadataKey('thought_signature')],
    );
    bool thought = false;
    if (rawThought is bool) {
      thought = rawThought;
    } else if (rawThought is String) {
      thought = rawThought.toLowerCase() == 'true';
    }
    return Part.text(
      root.text,
      thought: thought,
      thoughtSignature: thoughtSignature,
      partMetadata: _metadataOrNull(root.metadata),
    );
  }

  if (root is A2aFilePart) {
    final A2aFile file = root.file;
    final String? displayName =
        (file.name != null && file.name!.isNotEmpty)
            ? file.name
            : _parseDisplayName(root.metadata[getAdkMetadataKey('display_name')]);
    if (file is A2aFileWithUri) {
      final FileUriContext ctx = FileUriContext(
        uri: file.uri,
        mimeType: file.mimeType,
        name: displayName,
      );
      if (!policy.isAllowed(ctx)) {
        return _disallowedFilePart(
          uri: file.uri,
          name: displayName,
          mimeType: file.mimeType,
          partMetadata: _metadataOrNull(root.metadata),
          action: policy.onDisallowed,
        );
      }
      return Part.fromFileData(
        fileUri: file.uri,
        mimeType: file.mimeType,
        displayName: displayName,
        partMetadata: _metadataOrNull(root.metadata),
      );
    }
    if (file is A2aFileWithBytes) {
      List<int> bytes;
      try {
        bytes = base64Decode(file.bytes);
      } catch (_) {
        bytes = utf8.encode(file.bytes);
      }
      return Part.fromInlineData(
        mimeType: file.mimeType ?? 'application/octet-stream',
        data: bytes,
        displayName: displayName,
        partMetadata: _metadataOrNull(root.metadata),
      );
    }
    return null;
  }

  if (root is A2aDataPart) {
    final String metadataKey = getAdkMetadataKey(a2aDataPartMetadataTypeKey);
    final String? type = root.metadata[metadataKey] as String?;
    final List<int>? thoughtSignature = _parseThoughtSignature(
      root.metadata[getAdkMetadataKey('thought_signature')] ??
          root.data['thought_signature'] ??
          root.data['thoughtSignature'],
    );

    if (type == a2aDataPartMetadataTypeFunctionCall) {
      final String name = '${root.data['name'] ?? ''}';
      final Map<String, dynamic> args = _asMap(root.data['args']);
      final String? id = root.data['id'] as String?;
      if (name.isNotEmpty) {
        return Part.fromFunctionCall(
          name: name,
          args: args,
          id: id,
          thoughtSignature: thoughtSignature,
          partMetadata: _metadataOrNull(root.metadata),
        );
      }
    }

    if (type == a2aDataPartMetadataTypeFunctionResponse) {
      final String name = '${root.data['name'] ?? ''}';
      final Map<String, dynamic> response = _asMap(root.data['response']);
      final String? id = root.data['id'] as String?;
      final List<Part>? rawParts = _parseFunctionResponseParts(
        root.data['parts'],
      );
      final List<Part>? filteredParts = _filterFunctionResponseParts(
        rawParts,
        policy,
      );
      if (name.isNotEmpty) {
        final Part converted = Part.fromFunctionResponse(
          name: name,
          response: response,
          id: id,
          partMetadata: _metadataOrNull(root.metadata),
        );
        final FunctionResponse updatedFr = converted.functionResponse!.copyWith(
          parts: filteredParts,
        );
        return converted.copyWith(
          functionResponse: updatedFr,
          thoughtSignature: thoughtSignature,
        );
      }
    }

    if (type == a2aDataPartMetadataTypeCodeExecutionResult) {
      return Part(
        thoughtSignature: thoughtSignature,
        codeExecutionResult: Map<String, Object?>.from(root.data),
        partMetadata: _metadataOrNull(root.metadata),
      );
    }

    if (type == a2aDataPartMetadataTypeExecutableCode) {
      return Part(
        thoughtSignature: thoughtSignature,
        executableCode: Map<String, Object?>.from(root.data),
        partMetadata: _metadataOrNull(root.metadata),
      );
    }

    if (type == a2aDataPartMetadataTypeToolCall) {
      return Part(
        thoughtSignature: thoughtSignature,
        partMetadata: <String, Object?>{
          ...?_metadataOrNull(root.metadata),
          a2aDataPartMetadataTypeToolCall: Map<String, Object?>.from(root.data),
        },
      );
    }

    if (type == a2aDataPartMetadataTypeToolResponse) {
      return Part(
        thoughtSignature: thoughtSignature,
        partMetadata: <String, Object?>{
          ...?_metadataOrNull(root.metadata),
          a2aDataPartMetadataTypeToolResponse: Map<String, Object?>.from(
            root.data,
          ),
        },
      );
    }

    final List<int> encodedData = <int>[
      ...a2aDataPartStartTag,
      ...utf8.encode(
        jsonEncode(<String, Object?>{
          'data': root.data,
          'metadata': root.metadata,
        }),
      ),
      ...a2aDataPartEndTag,
    ];

    return Part.fromInlineData(
      mimeType: a2aDataPartTextMimeType,
      data: encodedData,
      partMetadata: _metadataOrNull(root.metadata),
    );
  }

  return null;
}

/// Returns an A2A-to-GenAI part converter that applies [policy].
A2APartToGenAIPartConverter makeA2aPartConverter(FileUriPolicy policy) {
  return (A2aPart a2aPart) =>
      convertA2aPartToGenaiPart(a2aPart, fileUriPolicy: policy);
}

/// Converts a GenAI [Part] into one or more [A2aPart] payloads.
Object? convertGenaiPartToA2aPart(Part part) {
  if (part.text != null) {
    final Map<String, Object?> metadata = <String, Object?>{};
    if (part.thought) {
      metadata[getAdkMetadataKey('thought')] = true;
    }
    final String? thoughtSignature = _serializeThoughtSignature(
      part.thoughtSignature,
    );
    if (thoughtSignature != null) {
      metadata[getAdkMetadataKey('thought_signature')] = thoughtSignature;
    }
    return A2aPart.text(
      part.text!,
      metadata: _mergePartMetadata(metadata, part.partMetadata),
    );
  }

  if (part.fileData != null) {
    final FileData file = part.fileData!;
    final Map<String, Object?> metadata = <String, Object?>{};
    final String? displayName = file.displayName;
    if (displayName != null && displayName.isNotEmpty) {
      metadata[getAdkMetadataKey('display_name')] = displayName;
    }
    return A2aPart.fileUri(
      file.fileUri,
      mimeType: file.mimeType,
      name: displayName,
      metadata: _mergePartMetadata(metadata, part.partMetadata),
    );
  }

  if (part.inlineData != null) {
    final InlineData blob = part.inlineData!;
    final List<int> data = blob.data;
    if (blob.mimeType == a2aDataPartTextMimeType &&
        _startsWith(data, a2aDataPartStartTag) &&
        _endsWith(data, a2aDataPartEndTag)) {
      final int start = a2aDataPartStartTag.length;
      final int end = data.length - a2aDataPartEndTag.length;
      final String payload = utf8.decode(data.sublist(start, end));
      final Map<String, Object?> json = _asMapObject(jsonDecode(payload));
      return A2aPart.data(
        _asMapObject(json['data']),
        metadata: _mergePartMetadata(
          _asMapObject(json['metadata']),
          part.partMetadata,
        ),
      );
    }

    return A2aPart.fileBytes(
      base64Encode(data),
      mimeType: blob.mimeType,
      name: blob.displayName,
      metadata: _mergePartMetadata(<String, Object?>{
        if (blob.displayName != null)
          getAdkMetadataKey('display_name'): blob.displayName,
      }, part.partMetadata),
    );
  }

  final String? thoughtSignature = _serializeThoughtSignature(
    part.thoughtSignature,
  );

  if (part.functionCall != null) {
    final FunctionCall call = part.functionCall!;
    return A2aPart.data(
      <String, Object?>{
        'name': call.name,
        'args': Map<String, Object?>.from(call.args),
        if (call.id != null) 'id': call.id,
        if (thoughtSignature case final String value)
          'thought_signature': value,
      },
      metadata: _mergePartMetadata(<String, Object?>{
        getAdkMetadataKey(a2aDataPartMetadataTypeKey):
            a2aDataPartMetadataTypeFunctionCall,
        getAdkMetadataKey('thought_signature'): ?thoughtSignature,
      }, part.partMetadata),
    );
  }

  if (part.functionResponse != null) {
    final FunctionResponse response = part.functionResponse!;
    final List<Map<String, Object?>>? serializedParts = response.parts
        ?.map((Part item) {
          if (item.fileData != null) {
            return <String, Object?>{
              'file_data': <String, Object?>{
                'file_uri': item.fileData!.fileUri,
                if (item.fileData!.mimeType != null)
                  'mime_type': item.fileData!.mimeType,
                if (item.fileData!.displayName != null)
                  'display_name': item.fileData!.displayName,
              },
            };
          }
          if (item.inlineData != null) {
            return <String, Object?>{
              'inline_data': <String, Object?>{
                'mime_type': item.inlineData!.mimeType,
                'data': base64Encode(item.inlineData!.data),
                if (item.inlineData!.displayName != null)
                  'display_name': item.inlineData!.displayName,
              },
            };
          }
          if (item.text != null) {
            return <String, Object?>{'text': item.text!};
          }
          return null;
        })
        .whereType<Map<String, Object?>>()
        .toList(growable: false);
    return A2aPart.data(
      <String, Object?>{
        'name': response.name,
        'response': Map<String, Object?>.from(response.response),
        if (response.id != null) 'id': response.id,
        if (serializedParts != null && serializedParts.isNotEmpty)
          'parts': serializedParts,
        if (thoughtSignature case final String value)
          'thought_signature': value,
      },
      metadata: _mergePartMetadata(<String, Object?>{
        getAdkMetadataKey(a2aDataPartMetadataTypeKey):
            a2aDataPartMetadataTypeFunctionResponse,
        getAdkMetadataKey('thought_signature'): ?thoughtSignature,
      }, part.partMetadata),
    );
  }

  if (part.codeExecutionResult != null) {
    return A2aPart.data(
      _asMapObject(part.codeExecutionResult),
      metadata: _mergePartMetadata(<String, Object?>{
        getAdkMetadataKey(a2aDataPartMetadataTypeKey):
            a2aDataPartMetadataTypeCodeExecutionResult,
        getAdkMetadataKey('thought_signature'): ?thoughtSignature,
      }, part.partMetadata),
    );
  }

  if (part.executableCode != null) {
    return A2aPart.data(
      _asMapObject(part.executableCode),
      metadata: _mergePartMetadata(<String, Object?>{
        getAdkMetadataKey(a2aDataPartMetadataTypeKey):
            a2aDataPartMetadataTypeExecutableCode,
        getAdkMetadataKey('thought_signature'): ?thoughtSignature,
      }, part.partMetadata),
    );
  }

  final Object? rawToolCall = part.partMetadata?[a2aDataPartMetadataTypeToolCall];
  if (rawToolCall is Map) {
    final Map<String, Object?> forwardedMetadata = <String, Object?>{
      ...?part.partMetadata,
    }..remove(a2aDataPartMetadataTypeToolCall);
    return A2aPart.data(
      _asMapObject(rawToolCall),
      metadata: _mergePartMetadata(<String, Object?>{
        getAdkMetadataKey(a2aDataPartMetadataTypeKey):
            a2aDataPartMetadataTypeToolCall,
        getAdkMetadataKey('thought_signature'): ?thoughtSignature,
      }, forwardedMetadata),
    );
  }

  final Object? rawToolResponse =
      part.partMetadata?[a2aDataPartMetadataTypeToolResponse];
  if (rawToolResponse is Map) {
    final Map<String, Object?> forwardedMetadata = <String, Object?>{
      ...?part.partMetadata,
    }..remove(a2aDataPartMetadataTypeToolResponse);
    return A2aPart.data(
      _asMapObject(rawToolResponse),
      metadata: _mergePartMetadata(<String, Object?>{
        getAdkMetadataKey(a2aDataPartMetadataTypeKey):
            a2aDataPartMetadataTypeToolResponse,
        getAdkMetadataKey('thought_signature'): ?thoughtSignature,
      }, forwardedMetadata),
    );
  }

  return null;
}

Map<String, Object?>? _metadataOrNull(Map<String, Object?> metadata) {
  if (getGoogleLlmVariant() == GoogleLLMVariant.vertexAi) {
    return null;
  }
  if (metadata.isEmpty) {
    return null;
  }
  return Map<String, Object?>.from(metadata);
}

Map<String, Object?>? _mergePartMetadata(
  Map<String, Object?> metadata,
  Map<String, Object?>? partMetadata,
) {
  if (partMetadata == null || partMetadata.isEmpty) {
    return metadata.isEmpty ? null : metadata;
  }
  final Map<String, Object?> merged = <String, Object?>{
    ...metadata,
    ...partMetadata,
  };
  if (merged.containsKey('videoMetadata') &&
      !merged.containsKey('video_metadata')) {
    merged['video_metadata'] = merged['videoMetadata'];
  }
  if (merged.containsKey('mediaResolution') &&
      !merged.containsKey('media_resolution')) {
    merged['media_resolution'] = merged['mediaResolution'];
  }
  return merged;
}

String? _parseDisplayName(Object? value) {
  if (value is! String) {
    return null;
  }
  final String trimmed = value.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  return trimmed;
}

List<int>? _parseThoughtSignature(Object? value) {
  if (value is List) {
    final List<int> bytes = <int>[];
    for (final Object? item in value) {
      if (item is num) {
        bytes.add(item.toInt());
      }
    }
    if (bytes.isNotEmpty) {
      return bytes;
    }
  }

  if (value is String) {
    final String trimmed = value.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    try {
      return base64Decode(trimmed);
    } catch (_) {
      return null;
    }
  }

  return null;
}

String? _serializeThoughtSignature(List<int>? thoughtSignature) {
  if (thoughtSignature == null || thoughtSignature.isEmpty) {
    return null;
  }
  return base64Encode(thoughtSignature);
}

Map<String, dynamic> _asMap(Object? value) {
  if (value is Map<String, dynamic>) {
    return Map<String, dynamic>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? value) {
      return MapEntry<String, dynamic>('${key ?? ''}', value);
    });
  }
  return <String, dynamic>{};
}

Map<String, Object?> _asMapObject(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? value) {
      return MapEntry<String, Object?>('${key ?? ''}', value);
    });
  }
  return <String, Object?>{};
}

bool _startsWith(List<int> value, List<int> prefix) {
  if (value.length < prefix.length) {
    return false;
  }
  for (int i = 0; i < prefix.length; i += 1) {
    if (value[i] != prefix[i]) {
      return false;
    }
  }
  return true;
}

bool _endsWith(List<int> value, List<int> suffix) {
  if (value.length < suffix.length) {
    return false;
  }
  final int offset = value.length - suffix.length;
  for (int i = 0; i < suffix.length; i += 1) {
    if (value[offset + i] != suffix[i]) {
      return false;
    }
  }
  return true;
}
