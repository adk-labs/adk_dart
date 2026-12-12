/// Conversion helpers between ADK tool metadata and MCP schema shape.
library;

import '../../models/llm_request.dart';
import '../base_tool.dart';

Object? _normalizeMcpInputSchema(Object? inputSchema) {
  if (inputSchema == null || (inputSchema is Map && inputSchema.isEmpty)) {
    return <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{},
    };
  }
  if (inputSchema is! Map) {
    return inputSchema;
  }
  final Map<String, Object?> normalized = Map<String, Object?>.from(
    inputSchema,
  );
  final Object? typeValue = normalized['type'];
  if (typeValue == null || (typeValue is String && typeValue.isEmpty)) {
    normalized['type'] = 'object';
  }
  if (normalized['type'] == 'object' && normalized['properties'] == null) {
    normalized['properties'] = <String, Object?>{};
  }
  return normalized;
}

/// The MCP tool descriptor map converted from ADK [tool].
Map<String, Object?> adkToMcpToolType(BaseTool tool) {
  final FunctionDeclaration? declaration = tool.getDeclaration();
  final Map<String, Object?> rawInputSchema = declaration == null
      ? <String, Object?>{}
      : geminiToJsonSchema(declaration.parameters);
  return <String, Object?>{
    'name': tool.name,
    'description': tool.description,
    'inputSchema': _normalizeMcpInputSchema(rawInputSchema),
  };
}

/// The JSON schema converted from Gemini schema format [geminiSchema].
Map<String, Object?> geminiToJsonSchema(Map<String, dynamic> geminiSchema) {
  return _convertSchemaNode(geminiSchema);
}

Map<String, Object?> _convertSchemaNode(Map<String, dynamic> schema) {
  final Map<String, Object?> result = <String, Object?>{};
  final Object? rawAnyOf = schema['anyOf'] ?? schema['any_of'];
  final Object? rawType = schema['type'];
  final String? normalizedType = rawType is String
      ? rawType.trim().toLowerCase()
      : null;
  final bool isUnspecifiedType =
      normalizedType == null ||
      normalizedType.isEmpty ||
      normalizedType == 'type_unspecified';
  final bool isUnionPlaceholder =
      normalizedType == 'object' &&
      rawAnyOf is List &&
      rawAnyOf.isNotEmpty &&
      schema['properties'] == null &&
      schema['additionalProperties'] == null &&
      schema['additional_properties'] == null &&
      rawAnyOf.any((Object? branch) {
        if (branch is! Map) {
          return false;
        }
        final Object? branchType = branch['type'];
        return branchType is String &&
            branchType.trim().toLowerCase() != 'object';
      });

  schema.forEach((String key, dynamic value) {
    switch (key) {
      case 'type':
        if (isUnspecifiedType || isUnionPlaceholder) {
          break;
        }
        if (value is String) {
          result['type'] = value.toLowerCase();
        } else {
          result['type'] = value;
        }
        break;
      case 'properties':
        if (value is Map) {
          result['properties'] = value.map((
            Object? propName,
            Object? propValue,
          ) {
            if (propValue is Map<String, dynamic>) {
              return MapEntry('$propName', _convertSchemaNode(propValue));
            }
            if (propValue is Map) {
              return MapEntry(
                '$propName',
                _convertSchemaNode(
                  propValue.map(
                    (Object? k, Object? v) => MapEntry('$k', v as dynamic),
                  ),
                ),
              );
            }
            return MapEntry('$propName', propValue);
          });
        }
        break;
      case 'items':
        if (value is Map<String, dynamic>) {
          result['items'] = _convertSchemaNode(value);
        } else if (value is Map) {
          result['items'] = _convertSchemaNode(
            value.map((Object? k, Object? v) => MapEntry('$k', v as dynamic)),
          );
        } else {
          result['items'] = value;
        }
        break;
      case 'anyOf':
      case 'any_of':
        if (value is List) {
          result['anyOf'] = value
              .map((Object? item) {
                if (item is Map<String, dynamic>) {
                  return _convertSchemaNode(item);
                }
                if (item is Map) {
                  return _convertSchemaNode(
                    item.map(
                      (Object? k, Object? v) => MapEntry('$k', v as dynamic),
                    ),
                  );
                }
                return item;
              })
              .toList(growable: false);
        }
        break;
      default:
        result[key] = value;
        break;
    }
  });
  return result;
}
