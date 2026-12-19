/// JSON schema inference helpers for function tool parameters.
library;

import 'dart:convert';

/// The JSON schema type inferred from runtime [value].
String? jsonSchemaTypeForValue(Object? value) {
  if (value == null) {
    return 'null';
  }
  if (value is String) {
    return 'string';
  }
  if (value is int) {
    return 'integer';
  }
  if (value is num) {
    return 'number';
  }
  if (value is bool) {
    return 'boolean';
  }
  if (value is List) {
    return 'array';
  }
  if (value is Map) {
    return 'object';
  }
  return null;
}

/// The [jsonSchema] with tuple `unevaluatedItems: false` parity behavior.
Map<String, dynamic> addUnevaluatedItemsToFixedLenTupleSchema(
  Map<String, dynamic> jsonSchema,
) {
  final Object? maxItems = jsonSchema['maxItems'];
  final Object? prefixItems = jsonSchema['prefixItems'];
  if (jsonSchema['type'] == 'array' &&
      maxItems is int &&
      prefixItems is List &&
      prefixItems.length == maxItems) {
    jsonSchema['unevaluatedItems'] = false;
  }
  return jsonSchema;
}

/// Whether [defaultValue] is compatible with [annotation].
bool isDefaultValueCompatible(Object? defaultValue, Object? annotation) {
  if (annotation == null) {
    return true;
  }
  if (defaultValue == null) {
    return true;
  }
  if (annotation is Type) {
    return _isInstanceOfType(defaultValue, annotation);
  }
  if (annotation is String) {
    return _isCompatibleWithTypeName(defaultValue, annotation);
  }
  if (annotation is List) {
    for (final Object? value in annotation) {
      if (isDefaultValueCompatible(defaultValue, value)) {
        return true;
      }
    }
    return false;
  }
  return true;
}

/// The parsed JSON schema entry for a parameter [name].
Map<String, dynamic> parseParameterSchema({
  required String name,
  Object? annotation,
  Object? defaultValue,
  List<Object?>? enumValues,
}) {
  if (enumValues != null) {
    final List<String> renderedEnum = <String>[
      for (final Object? member in enumValues)
        if (member != null)
          member is Enum
              ? '${renderEnumMembers(member)}'
              : renderEnumValue(member),
    ];
    final Map<String, dynamic> schema = <String, dynamic>{
      'type': 'string',
      'enum': renderedEnum,
    };
    if (defaultValue != null) {
      schema['default'] = jsonSchemaDefault(
        defaultValue: defaultValue,
        annotation: annotation,
        enumValues: enumValues,
      );
    }
    return <String, dynamic>{name: schema};
  }
  final Object inferredType =
      _schemaTypeFromAnnotation(annotation) ??
      jsonSchemaTypeForValue(defaultValue) ??
      'object';
  final Map<String, dynamic> schema = <String, dynamic>{'type': inferredType};
  if (defaultValue != null) {
    schema['default'] = jsonSchemaDefault(
      defaultValue: defaultValue,
      annotation: annotation,
    );
  }
  return <String, dynamic>{name: schema};
}

/// Renders a single enum [value] as a JSON-compatible string.
String renderEnumValue(Object? value) {
  if (value is String) {
    return value;
  }
  if (value is DateTime) {
    return value.toIso8601String();
  }
  try {
    return jsonEncode(value);
  } catch (error) {
    throw ArgumentError('Enum value $value is not JSON serializable: $error');
  }
}

Object? _readEnumCustomValue(Enum value) {
  try {
    return (value as dynamic).value;
  } catch (_) {
    return value.name;
  }
}

/// Recursively converts any [Enum] members inside [value] to strings.
Object? renderEnumMembers(Object? value) {
  if (value is Enum) {
    return renderEnumValue(_readEnumCustomValue(value));
  }
  if (value is Map) {
    return <Object?, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        entry.key is Enum
            ? renderEnumMembers(entry.key)
            : entry.key: renderEnumMembers(entry.value),
    };
  }
  if (value is Set) {
    final List<Object?> items = <Object?>[
      for (final Object? item in value) renderEnumMembers(item),
    ];
    try {
      items.sort((Object? a, Object? b) => (a as Comparable<Object>).compareTo(b as Object));
    } catch (_) {
      // Preserve order when elements are not mutually comparable.
    }
    return items;
  }
  if (value is List) {
    return <Object?>[for (final Object? item in value) renderEnumMembers(item)];
  }
  return value;
}

/// Computes the legacy fallback JSON schema `default` for [defaultValue].
Object? jsonSchemaDefault({
  required Object? defaultValue,
  Object? annotation,
  List<Object?>? enumValues,
}) {
  if (defaultValue == null) {
    return null;
  }
  if (enumValues == null && _isPrimitiveNumericOrBoolAnnotation(annotation)) {
    return defaultValue;
  }
  if (enumValues != null && defaultValue is! Enum) {
    for (final Object? member in enumValues) {
      if (member is Enum && _readEnumCustomValue(member) == defaultValue) {
        return renderEnumValue(defaultValue);
      }
      if (member == defaultValue) {
        return renderEnumValue(defaultValue);
      }
    }
  }
  return renderEnumMembers(defaultValue);
}

bool _isPrimitiveNumericOrBoolAnnotation(Object? annotation) {
  if (annotation is Type) {
    return annotation == int ||
        annotation == double ||
        annotation == num ||
        annotation == bool;
  }
  if (annotation is List) {
    final List<Object?> nonNull = annotation
        .where((Object? item) {
          if (item == null || item == Null) {
            return false;
          }
          if (item is String) {
            final String lower = item.trim().toLowerCase();
            return lower != 'none' && lower != 'nonetype' && lower != 'null';
          }
          return true;
        })
        .toList(growable: false);
    if (nonNull.length == 1) {
      return _isPrimitiveNumericOrBoolAnnotation(nonNull.first);
    }
    return false;
  }
  if (annotation is String) {
    String normalized = annotation.trim();
    while (true) {
      if (normalized.endsWith('?')) {
        normalized = normalized.substring(0, normalized.length - 1).trim();
        continue;
      }
      if (normalized.startsWith('Annotated[') && normalized.endsWith(']')) {
        final String inner = normalized.substring(10, normalized.length - 1);
        final int commaIdx = _findTopLevelComma(inner);
        if (commaIdx > 0) {
          normalized = inner.substring(0, commaIdx).trim();
          continue;
        }
      }
      if (normalized.startsWith('Optional[') && normalized.endsWith(']')) {
        normalized = normalized.substring(9, normalized.length - 1).trim();
        continue;
      }
      if (normalized.startsWith('Union[') && normalized.endsWith(']')) {
        final List<String> parts = _splitTopLevelUnion(
          normalized.substring(6, normalized.length - 1),
          ',',
        );
        final List<String> nonNull = parts
            .where((String p) => !_isNullAnnotationString(p))
            .toList(growable: false);
        if (nonNull.length == 1) {
          normalized = nonNull.first.trim();
          continue;
        }
      }
      final List<String> pipeParts = _splitTopLevelUnion(normalized, '|');
      if (pipeParts.length > 1) {
        final List<String> nonNull = pipeParts
            .where((String p) => !_isNullAnnotationString(p))
            .toList(growable: false);
        if (nonNull.length == 1) {
          normalized = nonNull.first.trim();
          continue;
        }
      }
      break;
    }
    final String lower = normalized.toLowerCase();
    return lower == 'int' ||
        lower == 'integer' ||
        lower == 'float' ||
        lower == 'double' ||
        lower == 'number' ||
        lower == 'num' ||
        lower == 'bool' ||
        lower == 'boolean';
  }
  return false;
}

bool _isNullAnnotationString(String value) {
  final String lower = value.trim().toLowerCase();
  return lower == 'none' || lower == 'nonetype' || lower == 'null';
}

int _findTopLevelComma(String input) {
  int depth = 0;
  for (int i = 0; i < input.length; i += 1) {
    final String ch = input[i];
    if (ch == '[' || ch == '(' || ch == '{') {
      depth += 1;
    } else if (ch == ']' || ch == ')' || ch == '}') {
      if (depth > 0) {
        depth -= 1;
      }
    } else if (ch == ',' && depth == 0) {
      return i;
    }
  }
  return -1;
}

List<String> _splitTopLevelUnion(String input, String delimiter) {
  final List<String> parts = <String>[];
  int depth = 0;
  int start = 0;
  for (int i = 0; i < input.length; i += 1) {
    final String ch = input[i];
    if (ch == '[' || ch == '(' || ch == '{') {
      depth += 1;
    } else if (ch == ']' || ch == ')' || ch == '}') {
      if (depth > 0) {
        depth -= 1;
      }
    } else if (ch == delimiter && depth == 0) {
      parts.add(input.substring(start, i));
      start = i + 1;
    }
  }
  parts.add(input.substring(start));
  return parts;
}

String? _resolveScalarSchemaType(Map<dynamic, dynamic> schema) {
  final Object? rawType = schema['type'];
  if (rawType is String) {
    final String lower = rawType.toLowerCase();
    return lower == 'null' ? null : lower;
  }
  if (rawType is List) {
    final List<String> nonNull = <String>[
      for (final Object? item in rawType)
        if (item != null && '$item'.toLowerCase() != 'null')
          '$item'.toLowerCase(),
    ];
    if (nonNull.length == 1) {
      return nonNull.first;
    }
    return null;
  }
  final Object? options = schema['anyOf'] ?? schema['oneOf'];
  if (options is List) {
    final List<String> nonNullBranches = <String>[];
    for (final Object? option in options) {
      if (option is! Map) {
        return null;
      }
      final Object? optionType = option['type'];
      if (optionType is String && optionType.toLowerCase() == 'null') {
        continue;
      }
      final String? resolved = _resolveScalarSchemaType(option);
      if (resolved == null) {
        return null;
      }
      nonNullBranches.add(resolved);
    }
    if (nonNullBranches.length == 1) {
      return nonNullBranches.first;
    }
  }
  return null;
}

/// Normalizes non-string `enum` values and `default` values in [schema] to
/// string schemas for legacy fallback function declarations.
Map<String, dynamic> normalizeLegacyEnumSchema(Map<String, dynamic> schema) {
  final Map<String, dynamic> result = Map<String, dynamic>.from(schema);
  if (result['enum'] is List) {
    final List<Object?> rawEnum = result['enum'] as List<Object?>;
    result['type'] = 'string';
    result['enum'] = <String>[
      for (final Object? item in rawEnum)
        if (item != null)
          item is Enum ? '${renderEnumMembers(item)}' : renderEnumValue(item),
    ];
    if (result.containsKey('default') && result['default'] != null) {
      final Object? def = result['default'];
      result['default'] = def is Enum
          ? '${renderEnumMembers(def)}'
          : renderEnumValue(def);
    }
  } else if (result.containsKey('default') && result['default'] != null) {
    final String? t = _resolveScalarSchemaType(result);
    final bool isScalarNumOrBool =
        t == 'integer' || t == 'number' || t == 'boolean';
    if (!isScalarNumOrBool) {
      result['default'] = renderEnumMembers(result['default']);
    }
  }
  if (result['properties'] is Map) {
    final Map<String, dynamic> props = <String, dynamic>{};
    (result['properties'] as Map).forEach((Object? k, Object? v) {
      props['$k'] = v is Map
          ? normalizeLegacyEnumSchema(
              v.map((Object? pk, Object? pv) => MapEntry('$pk', pv)),
            )
          : v;
    });
    result['properties'] = props;
  }
  if (result['items'] is Map) {
    result['items'] = normalizeLegacyEnumSchema(
      (result['items'] as Map).map(
        (Object? k, Object? v) => MapEntry('$k', v),
      ),
    );
  }
  for (final String key in const <String>['anyOf', 'oneOf', 'prefixItems']) {
    if (result[key] is List) {
      result[key] = <Object?>[
        for (final Object? item in result[key] as List<Object?>)
          item is Map
              ? normalizeLegacyEnumSchema(
                  item.map((Object? k, Object? v) => MapEntry('$k', v)),
                )
              : item,
      ];
    }
  }
  return result;
}

Object? _schemaTypeFromAnnotation(Object? annotation) {
  if (annotation is List) {
    final List<String> types = <String>[];
    for (final Object? item in annotation) {
      final Object? type = _schemaTypeFromAnnotation(item);
      if (type is String) {
        if (!types.contains(type)) {
          types.add(type);
        }
      } else if (type is List) {
        for (final Object? nestedType in type) {
          if (nestedType is String && !types.contains(nestedType)) {
            types.add(nestedType);
          }
        }
      }
    }
    if (types.isEmpty) {
      return null;
    }
    return types.length == 1 ? types.single : types;
  }
  if (annotation is String) {
    final String normalized = annotation.toLowerCase();
    switch (normalized) {
      case 'string':
      case 'str':
        return 'string';
      case 'int':
      case 'integer':
        return 'integer';
      case 'double':
      case 'num':
      case 'float':
      case 'number':
        return 'number';
      case 'bool':
      case 'boolean':
        return 'boolean';
      case 'list':
      case 'array':
        return 'array';
      case 'map':
      case 'dict':
      case 'object':
        return 'object';
      case 'null':
        return 'null';
    }
  }
  if (annotation is Type) {
    if (annotation == Null) {
      return 'null';
    }
    if (annotation == String) {
      return 'string';
    }
    if (annotation == int) {
      return 'integer';
    }
    if (annotation == double || annotation == num) {
      return 'number';
    }
    if (annotation == bool) {
      return 'boolean';
    }
    if (annotation == List) {
      return 'array';
    }
    if (annotation == Map) {
      return 'object';
    }
  }
  return null;
}

bool _isInstanceOfType(Object value, Type type) {
  if (type == String) {
    return value is String;
  }
  if (type == int) {
    return value is int;
  }
  if (type == double) {
    return value is double;
  }
  if (type == num) {
    return value is num;
  }
  if (type == bool) {
    return value is bool;
  }
  if (type == List) {
    return value is List;
  }
  if (type == Map) {
    return value is Map;
  }
  return true;
}

bool _isCompatibleWithTypeName(Object value, String typeName) {
  final String normalized = typeName.toLowerCase();
  switch (normalized) {
    case 'string':
    case 'str':
      return value is String;
    case 'int':
    case 'integer':
      return value is int;
    case 'double':
    case 'float':
    case 'number':
      return value is num;
    case 'bool':
    case 'boolean':
      return value is bool;
    case 'array':
    case 'list':
      return value is List;
    case 'object':
    case 'map':
    case 'dict':
      return value is Map;
    default:
      return true;
  }
}
