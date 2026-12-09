/// JSON-schema normalization helpers used by Gemini tool declarations.
library;

import 'dart:convert';

/// Converts [text] to snake_case.
String toSnakeCase(String text) {
  String value = text.replaceAll(RegExp(r'[^a-zA-Z0-9]+'), '_');
  value = value.replaceAllMapped(
    RegExp(r'([a-z0-9])([A-Z])'),
    (Match m) => '${m.group(1)}_${m.group(2)}',
  );
  value = value.replaceAllMapped(
    RegExp(r'([A-Z]+)([A-Z][a-z])'),
    (Match m) => '${m.group(1)}_${m.group(2)}',
  );
  value = value.toLowerCase();
  value = value.replaceAll(RegExp(r'_+'), '_');
  value = value.replaceAll(RegExp(r'^_+|_+$'), '');
  return value;
}

/// Resolves a URI-fragment JSON Pointer (e.g. '#' or '#/path/to/node').
///
/// Returns the referenced value, or `null` if the pointer is not a valid URI
/// fragment, the path does not exist, or the target value itself is `null`.
Object? _resolveJsonPointer(String refPath, Map<String, dynamic> root) {
  if (refPath == '#') {
    return root;
  }
  if (!refPath.startsWith('#/')) {
    return null;
  }
  final List<String> parts = refPath.substring(2).split('/');
  Object? current = root;
  for (final String rawPart in parts) {
    final String part = Uri.decodeComponent(rawPart)
        .replaceAll('~1', '/')
        .replaceAll('~0', '~');
    if (current is Map) {
      if (!current.containsKey(part)) {
        return null;
      }
      current = current[part];
    } else if (current is List) {
      if (!RegExp(r'^(?:0|[1-9][0-9]*)$').hasMatch(part)) {
        return null;
      }
      final int idx = int.parse(part);
      if (idx >= current.length) {
        return null;
      }
      current = current[idx];
    } else {
      return null;
    }
  }
  return current;
}

const int _maxSchemaRefDepth = 32;
const int _maxSchemaExpansions = 2048;

/// Resolves local `$ref` entries using JSON Pointers and schema-level `$defs` / `definitions`.
///
/// Caps resolved string `$ref` expansions at [maxDepth] (default 32) and
/// [maxExpansions] (default 2048), throwing [ArgumentError] when exceeded.
Map<String, dynamic> dereferenceSchema(
  Map<String, dynamic> schema, {
  int maxDepth = _maxSchemaRefDepth,
  int maxExpansions = _maxSchemaExpansions,
}) {
  final Map<String, dynamic> defs = <String, dynamic>{
    ..._castMap(schema['definitions']),
    ..._castMap(schema[r'$defs']),
  };
  final Map<String, dynamic> rootSchema = <String, dynamic>{
    for (final MapEntry<String, dynamic> entry in schema.entries)
      if (entry.key != r'$defs' && entry.key != 'definitions')
        entry.key: entry.value,
  };
  int expansionsCount = 0;

  dynamic resolveRefs(dynamic node, Set<String> activeRefs, int depth) {
    if (node is Map) {
      final Map<String, dynamic> map = _castMap(node);
      final Object? rawRef = map[r'$ref'];
      if (rawRef is String) {
        final String refUri = rawRef;
        final String refKey = refUri.split('/').last;
        if (activeRefs.contains(refUri)) {
          return <String, dynamic>{
            'type': 'object',
            'description': 'Circular reference to $refKey',
          };
        }

        // Try to resolve as a JSON Pointer reference (e.g. #/properties/foo or #).
        Object? resolved = _resolveJsonPointer(refUri, schema);
        if (identical(resolved, schema)) {
          resolved = rootSchema;
        } else if (resolved is! Map) {
          // Fall back to defs lookup if the definition key exists.
          if (resolved == null &&
              defs.containsKey(refKey) &&
              defs[refKey] is Map) {
            resolved = defs[refKey];
          } else {
            return map;
          }
        }

        if (depth >= maxDepth) {
          throw ArgumentError(
            'Schema \$ref recursion depth limit of $maxDepth exceeded.',
          );
        }
        expansionsCount += 1;
        if (expansionsCount > maxExpansions) {
          throw ArgumentError(
            'Schema \$ref expansion limit of $maxExpansions exceeded.',
          );
        }

        final Map<String, dynamic> resolvedCopy = _castMap(resolved);
        final Map<String, dynamic> subSchemaCopy = _castMap(map)..remove(r'$ref');
        resolvedCopy.addAll(subSchemaCopy);
        return resolveRefs(resolvedCopy, <String>{...activeRefs, refUri}, depth + 1);
      }
      return map.map((String key, dynamic value) {
        return MapEntry(key, resolveRefs(value, activeRefs, depth));
      });
    }
    if (node is List) {
      return node
          .map((dynamic item) => resolveRefs(item, activeRefs, depth))
          .toList(growable: false);
    }
    return node;
  }

  return _castMap(resolveRefs(rootSchema, <String>{}, 0));
}

const Set<String> _geminiSupportedSchemaFields = <String>{
  'type',
  'format',
  'title',
  'description',
  'nullable',
  'enum',
  'max_items',
  'min_items',
  'properties',
  'required',
  'min_properties',
  'max_properties',
  'minimum',
  'maximum',
  'min_length',
  'max_length',
  'pattern',
  'example',
  'any_of',
  'property_ordering',
  'default',
  'items',
  'defs',
};

/// Normalizes schema keys and formats to Gemini-compatible values.
Map<String, dynamic> sanitizeSchemaFormatsForGemini(
  Map<String, dynamic> schema, {
  bool preserveNullType = false,
}) {
  dynamic sanitize(dynamic node, {bool preserveNull = false}) {
    if (node is List) {
      return node
          .map((dynamic item) => sanitize(item, preserveNull: preserveNull))
          .toList(growable: false);
    }
    if (node is bool) {
      return <String, dynamic>{'type': 'object'};
    }
    if (node is! Map) {
      return node;
    }

    final Map<String, dynamic> source = _castMap(node);
    final Map<String, dynamic> out = <String, dynamic>{};

    source.forEach((String rawFieldName, dynamic rawFieldValue) {
      final String fieldName = toSnakeCase(rawFieldName);
      switch (fieldName) {
        case 'items':
          out[fieldName] = sanitize(rawFieldValue);
          break;
        case 'any_of':
        case 'one_of':
          if (rawFieldValue is List) {
            out['any_of'] = rawFieldValue
                .map((dynamic item) => sanitize(item, preserveNull: true))
                .toList(growable: false);
          }
          break;
        case 'properties':
        case 'defs':
          if (rawFieldValue is Map) {
            out[fieldName] = rawFieldValue.map((Object? key, Object? value) {
              return MapEntry('$key', sanitize(value));
            });
          }
          break;
        case 'format':
          final String? type = source['type'] is String
              ? source['type'] as String
              : null;
          if (type == 'integer' || type == 'number') {
            if (rawFieldValue == 'int32' || rawFieldValue == 'int64') {
              out[fieldName] = rawFieldValue;
            }
          } else if (type == 'string') {
            if (rawFieldValue == 'date-time' || rawFieldValue == 'enum') {
              out[fieldName] = rawFieldValue;
            }
          }
          break;
        case 'const':
          if (rawFieldValue != null) {
            out[fieldName] = rawFieldValue;
          }
          break;
        default:
          if (rawFieldValue != null &&
              _geminiSupportedSchemaFields.contains(fieldName)) {
            out[fieldName] = rawFieldValue;
          }
      }
    });

    _normalizeEnumAndConst(out);
    return sanitizeSchemaType(out, preserveNullType: preserveNull);
  }

  return _castMap(sanitize(schema, preserveNull: preserveNullType));
}

void _normalizeEnumAndConst(Map<String, dynamic> schema) {
  if (!schema.containsKey('type')) {
    final Object? enumValues = schema['enum'];
    if (enumValues is List && enumValues.isNotEmpty) {
      final String? inferredType = _inferPrimitiveSchemaType(enumValues);
      if (inferredType != null) {
        schema['type'] = inferredType;
      }
    } else if (schema.containsKey('const')) {
      final Object? constValue = schema['const'];
      final String? inferredType = _inferPrimitiveSchemaType(<Object?>[
        constValue,
      ]);
      if (inferredType != null) {
        schema['type'] = inferredType;
      }
      schema['enum'] = <Object?>[constValue];
    }
  } else if (schema.containsKey('const') && !schema.containsKey('enum')) {
    schema['enum'] = <Object?>[schema['const']];
  }

  schema.remove('const');

  final Object? enumValues = schema['enum'];
  if (enumValues is List) {
    final List<Object?> nonNull = enumValues
        .where((Object? value) => value != null)
        .toList(growable: false);
    if (schema['type'] == 'string') {
      schema['enum'] = nonNull
          .map((Object? value) => '$value')
          .toList(growable: false);
    } else {
      schema['enum'] = nonNull;
    }
  }
}

String? _inferPrimitiveSchemaType(List<Object?> values) {
  if (values.isEmpty) {
    return null;
  }

  String? inferred;
  for (final Object? value in values) {
    final String? current = switch (value) {
      String() => 'string',
      num() => 'number',
      bool() => 'boolean',
      _ => null,
    };
    if (current == null) {
      return null;
    }
    inferred ??= current;
    if (inferred != current) {
      return null;
    }
  }
  return inferred;
}

/// Normalizes the `type` field and ensures required array defaults.
Map<String, dynamic> sanitizeSchemaType(
  Map<String, dynamic> schema, {
  bool preserveNullType = false,
}) {
  if (schema.isEmpty) {
    schema['type'] = 'object';
  }

  final Object? type = schema['type'];
  if (type is List) {
    final List<Object?> withoutNull = type
        .where((Object? value) => value != 'null')
        .toList();
    final bool nullable = withoutNull.length != type.length;
    Object nonNullType = withoutNull.isNotEmpty ? withoutNull.first! : 'object';
    if (withoutNull.contains('array')) {
      nonNullType = 'array';
    }
    schema['type'] = nullable ? <Object>[nonNullType, 'null'] : nonNullType;
  } else if (type == 'null' && !preserveNullType) {
    schema['type'] = <String>['object', 'null'];
  }

  final Object? schemaType = schema['type'];
  final bool isArray =
      schemaType == 'array' ||
      (schemaType is List && schemaType.contains('array'));
  if (isArray) {
    schema.putIfAbsent('items', () => <String, dynamic>{'type': 'string'});
  }
  return schema;
}

/// Converts an OpenAPI-style schema into a Gemini-ready schema.
Map<String, dynamic> toGeminiSchema(Map<String, dynamic> openApiSchema) {
  final Map<String, dynamic> dereferenced = dereferenceSchema(openApiSchema);
  return sanitizeSchemaFormatsForGemini(dereferenced);
}

Map<String, dynamic> _castMap(Object? value) {
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, dynamic>{};
}

/// Encodes [schema] to a JSON string.
String encodeSchemaJson(Map<String, dynamic> schema) {
  return jsonEncode(schema);
}
