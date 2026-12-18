/// JSON schema transformation and validation helpers.
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;

import '../errors/input_validation_error.dart';
import '../flows/llm_flows/_fencing.dart';
import '../models/llm_request.dart';

bool _jsonSchemaEqual(Object? left, Object? right) {
  if (left is bool || right is bool) {
    return left is bool && right is bool && left == right;
  }
  if (left is num && right is num) {
    return left == right;
  }
  if (left is List && right is List) {
    if (left.length != right.length) {
      return false;
    }
    for (int i = 0; i < left.length; i++) {
      if (!_jsonSchemaEqual(left[i], right[i])) {
        return false;
      }
    }
    return true;
  }
  if (left is Map && right is Map) {
    if (left.length != right.length) {
      return false;
    }
    for (final Object? key in left.keys) {
      if (!right.containsKey(key) ||
          !_jsonSchemaEqual(left[key], right[key])) {
        return false;
      }
    }
    return true;
  }
  return left == right;
}

const List<String> _nullableUnionKeys = <String>[
  r'$ref',
  r'$dynamicRef',
  'allOf',
  'all_of',
  'oneOf',
  'one_of',
  'not',
  'if',
  'then',
  'else',
];

/// Recursively lowercases `type` values in a JSON schema [value].
///
/// When [convertNullable] is `true`, strips OpenAPI 3.0 `nullable: true`
/// flags and widens the schema to accept `null` in standard JSON Schema form.
///
/// Nested subschemas are reached through JSON Schema subschema keywords only,
/// so a `type` key inside a `default` or `example` value is left untouched.
void lowercaseSchemaTypes(Object? value, {bool convertNullable = true}) {
  if (value is List) {
    for (final Object? item in value) {
      lowercaseSchemaTypes(item, convertNullable: convertNullable);
    }
    return;
  }
  if (value is! Map) {
    return;
  }

  for (final String dictKey in const <String>[
    r'$defs',
    'definitions',
    'defs',
    'dependentSchemas',
    'patternProperties',
    'properties',
  ]) {
    final Object? childDict = value[dictKey];
    if (childDict is Map) {
      for (final Object? childValue in childDict.values) {
        lowercaseSchemaTypes(childValue, convertNullable: convertNullable);
      }
    }
  }

  for (final String singleKey in const <String>[
    'additionalItems',
    'additionalProperties',
    'additional_properties',
    'contains',
    'else',
    'if',
    'items',
    'not',
    'propertyNames',
    'then',
    'unevaluatedItems',
    'unevaluatedProperties',
  ]) {
    final Object? childValue = value[singleKey];
    if (childValue is Map || childValue is List) {
      lowercaseSchemaTypes(childValue, convertNullable: convertNullable);
    }
  }

  for (final String listKey in const <String>[
    'allOf',
    'all_of',
    'anyOf',
    'any_of',
    'oneOf',
    'one_of',
    'prefixItems',
  ]) {
    final Object? childList = value[listKey];
    if (childList is List) {
      lowercaseSchemaTypes(childList, convertNullable: convertNullable);
    }
  }

  final Object? schemaType = value['type'];
  if (schemaType is String) {
    value['type'] = schemaType.toLowerCase();
  } else if (schemaType is List) {
    value['type'] = <Object?>[
      for (final Object? item in schemaType)
        item is String ? item.toLowerCase() : item,
    ];
  }

  if (!convertNullable) {
    return;
  }
  final Object? nullableFlag = value.remove('nullable');
  if (nullableFlag != true) {
    return;
  }

  final Object? currentType = value['type'];
  if (currentType is String) {
    value['type'] = currentType == 'null'
        ? <Object?>['null']
        : <Object?>[currentType, 'null'];
  } else if (currentType is List) {
    final List<Object?> nextType = List<Object?>.from(currentType);
    if (!nextType.contains('null')) {
      nextType.add('null');
    }
    value['type'] = nextType;
  }

  if (value.containsKey('const')) {
    final Object? constant = value.remove('const');
    if (value.containsKey('enum')) {
      final Object? rawEnum = value['enum'];
      if (rawEnum is List) {
        value['enum'] = rawEnum.any((Object? e) => _jsonSchemaEqual(e, constant))
            ? <Object?>[constant]
            : <Object?>[];
      }
    } else {
      value['enum'] = <Object?>[constant];
    }
  }

  if (value['enum'] is List) {
    final List<Object?> enumValues = List<Object?>.from(value['enum'] as List);
    if (!enumValues.any((Object? e) => e == null)) {
      enumValues.add(null);
    }
    value['enum'] = enumValues;
  }

  final bool hasType = value.containsKey('type');
  final bool hasAnyOf =
      value.containsKey('anyOf') || value.containsKey('any_of');
  final bool needsUnion =
      _nullableUnionKeys.any(value.containsKey) || (hasType && hasAnyOf);
  if (needsUnion) {
    final Map<String, Object?> constraints = <String, Object?>{};
    for (final String key in <String>[
      ..._nullableUnionKeys,
      'anyOf',
      'any_of',
    ]) {
      if (value.containsKey(key)) {
        constraints[key] = value.remove(key);
      }
    }
    value['anyOf'] = <Object?>[
      constraints,
      <String, Object?>{'type': 'null'},
    ];
  } else if (!hasType) {
    for (final String anyOfKey in const <String>['anyOf', 'any_of']) {
      final Object? branch = value[anyOfKey];
      if (branch is List) {
        final List<Object?> nextBranch = List<Object?>.from(branch);
        nextBranch.add(<String, Object?>{'type': 'null'});
        value[anyOfKey] = nextBranch;
      }
    }
  }
}

Object? _deepCopyJsonValue(Object? value) {
  if (value is Map) {
    return value.map<String, dynamic>(
      (Object? k, Object? v) =>
          MapEntry<String, dynamic>(k.toString(), _deepCopyJsonValue(v)),
    );
  }
  if (value is List) {
    return value.map<Object?>(_deepCopyJsonValue).toList();
  }
  return value;
}

/// Recursively transforms a JSON [schema] for OpenAI strict structured outputs.
///
/// OpenAI strict mode requires:
/// 1. `additionalProperties: false` on all object schemas (including nested/`$defs`).
/// 2. All properties listed in `required` (no optional omissions).
/// 3. `$ref` nodes must have no sibling keywords (e.g., no `description` next to
///    `$ref`), except a root `$ref` beside `$defs` which is inlined first so
///    the `$defs` it points to are preserved.
///
/// Mutates [schema] in place.
void enforceStrictOpenAiSchema(Map<String, Object?> schema) {
  // A root $ref beside $defs (Pydantic's form for a recursive model) is
  // inlined, so the root is an object and the $defs it points to are kept.
  // Root keys win over the definition's; `seen` stops a cyclic $ref chain.
  final Object? defs = schema[r'$defs'];
  final Set<String> seen = <String>{};
  while (defs is Map) {
    final Object? ref = schema[r'$ref'];
    if (ref is! String || !ref.startsWith(r'#/$defs/')) {
      break;
    }
    final String name = ref.substring(r'#/$defs/'.length);
    final Object? target = defs[name];
    if (seen.contains(name) || target is! Map) {
      break;
    }
    seen.add(name);
    schema.remove(r'$ref');
    for (final MapEntry<Object?, Object?> entry in target.entries) {
      final String key = entry.key.toString();
      schema.putIfAbsent(key, () => _deepCopyJsonValue(entry.value));
    }
  }

  // Strip sibling keywords from $ref nodes (OpenAI rejects them).
  if (schema.containsKey(r'$ref')) {
    for (final String key in schema.keys.toList()) {
      if (key != r'$ref') {
        schema.remove(key);
      }
    }
    return;
  }

  // Ensure all object schemas have additionalProperties: false and list every
  // property as required.
  final Object? schemaType = schema['type'];
  final bool isObject =
      schemaType == 'object' ||
      (schemaType is List && schemaType.contains('object'));
  if (isObject && schema['properties'] is Map) {
    final Map<dynamic, dynamic> props =
        schema['properties'] as Map<dynamic, dynamic>;
    schema['additionalProperties'] = false;
    final List<String> requiredKeys =
        props.keys.map((Object? k) => k.toString()).toList()..sort();
    schema['required'] = requiredKeys;
  }

  // Recurse into $defs.
  final Object? rawDefs = schema[r'$defs'];
  if (rawDefs is Map) {
    for (final Object? key in rawDefs.keys.toList()) {
      final Object? defn = rawDefs[key];
      if (defn is Map<String, Object?>) {
        enforceStrictOpenAiSchema(defn);
      } else if (defn is Map) {
        final Map<String, Object?> converted = defn.map(
          (Object? k, Object? v) => MapEntry<String, Object?>(k.toString(), v),
        );
        enforceStrictOpenAiSchema(converted);
        rawDefs[key] = converted;
      }
    }
  }

  // Recurse into property schemas.
  final Object? rawProps = schema['properties'];
  if (rawProps is Map) {
    for (final Object? key in rawProps.keys.toList()) {
      final Object? prop = rawProps[key];
      if (prop is Map<String, Object?>) {
        enforceStrictOpenAiSchema(prop);
      } else if (prop is Map) {
        final Map<String, Object?> converted = prop.map(
          (Object? k, Object? v) => MapEntry<String, Object?>(k.toString(), v),
        );
        enforceStrictOpenAiSchema(converted);
        rawProps[key] = converted;
      }
    }
  }

  // Recurse into combinators.
  for (final String key in const <String>['anyOf', 'oneOf', 'allOf']) {
    final Object? rawCombinator = schema[key];
    if (rawCombinator is List) {
      for (int i = 0; i < rawCombinator.length; i++) {
        final Object? item = rawCombinator[i];
        if (item is Map<String, Object?>) {
          enforceStrictOpenAiSchema(item);
        } else if (item is Map) {
          final Map<String, Object?> converted = item.map(
            (Object? k, Object? v) =>
                MapEntry<String, Object?>(k.toString(), v),
          );
          enforceStrictOpenAiSchema(converted);
          rawCombinator[i] = converted;
        }
      }
    }
  }

  // Recurse into array item schemas.
  final Object? rawItems = schema['items'];
  if (rawItems is Map<String, Object?>) {
    enforceStrictOpenAiSchema(rawItems);
  } else if (rawItems is Map) {
    final Map<String, Object?> converted = rawItems.map(
      (Object? k, Object? v) => MapEntry<String, Object?>(k.toString(), v),
    );
    enforceStrictOpenAiSchema(converted);
    schema['items'] = converted;
  }
}

/// Path-based validation alias specification for nested map and list lookups.
class AliasPath {
  /// Creates a validation alias path from [first] and optional [second],
  /// [third], and [fourth] path segments.
  AliasPath(Object first, [Object? second, Object? third, Object? fourth])
    : path = <Object>[first, ?second, ?third, ?fourth];

  /// Creates a validation alias path from an explicit list of [path] segments.
  const AliasPath.fromList(this.path);

  /// The ordered lookup path segments (`String` for map keys, `int` for list indices).
  final List<Object> path;

  /// Resolves this path against [data] and returns a `(found, value)` record.
  (bool, Object?) resolve(Map<String, Object?> data) {
    if (path.isEmpty) {
      return (false, null);
    }
    Object? current = data;
    for (final Object segment in path) {
      if (current is Map && segment is String) {
        if (!current.containsKey(segment)) {
          return (false, null);
        }
        current = current[segment];
      } else if (current is List && segment is int) {
        if (segment < 0 || segment >= current.length) {
          return (false, null);
        }
        current = current[segment];
      } else {
        return (false, null);
      }
    }
    return (true, current);
  }
}

/// Ordered set of candidate validation aliases (`String` or [AliasPath]).
class AliasChoices {
  /// Creates alias choices from [first] and optional [second], [third],
  /// [fourth], and [fifth] candidate aliases.
  AliasChoices(
    Object first, [
    Object? second,
    Object? third,
    Object? fourth,
    Object? fifth,
  ]) : choices = <Object>[first, ?second, ?third, ?fourth, ?fifth];

  /// Creates alias choices from an explicit list of [choices].
  const AliasChoices.fromList(this.choices);

  /// The candidate aliases (`String` or [AliasPath]) evaluated in order.
  final List<Object> choices;
}

/// Field metadata declaration for alias-aware input validation.
class FieldInfo {
  /// Creates field metadata with optional [alias], [validationAlias], and [defaultValue].
  const FieldInfo({this.alias, this.validationAlias, this.defaultValue});

  /// The string alias for the field.
  final String? alias;

  /// The validation alias (`String`, [AliasPath], or [AliasChoices]).
  final Object? validationAlias;

  /// The default value when no input key matches.
  final Object? defaultValue;
}

/// Returns top-level map keys that [fields] consume during validation.
Set<String> topLevelInputKeys(Map<String, Object?> fields) {
  final Set<String> keys = fields.keys.toSet();
  for (final Object? rawField in fields.values) {
    String? alias;
    Object? validationAlias;
    if (rawField is FieldInfo) {
      alias = rawField.alias;
      validationAlias = rawField.validationAlias;
    } else if (rawField is Map) {
      final Object? rawAlias = rawField['alias'];
      if (rawAlias is String) {
        alias = rawAlias;
      }
      validationAlias =
          rawField['validation_alias'] ?? rawField['validationAlias'];
    } else if (rawField != null) {
      final dynamic dyn = rawField;
      try {
        final Object? a = dyn.alias;
        if (a is String) {
          alias = a;
        }
      } catch (_) {}
      try {
        validationAlias = dyn.validationAlias;
      } catch (_) {
        try {
          validationAlias = dyn.validation_alias;
        } catch (_) {}
      }
    }

    if (alias != null) {
      keys.add(alias);
    }
    if (validationAlias is String) {
      keys.add(validationAlias);
    } else if (validationAlias is AliasPath) {
      if (validationAlias.path.isNotEmpty &&
          validationAlias.path.first is String) {
        keys.add(validationAlias.path.first as String);
      }
    } else if (validationAlias is AliasChoices) {
      for (final Object choice in validationAlias.choices) {
        if (choice is String) {
          keys.add(choice);
        } else if (choice is AliasPath &&
            choice.path.isNotEmpty &&
            choice.path.first is String) {
          keys.add(choice.path.first as String);
        }
      }
    }
  }
  return keys;
}

/// Resolves the input value for [fieldName] and [fieldInfo] from [data].
///
/// Returns a `(matched, value)` record according to [FieldInfo.validationAlias]
/// and [FieldInfo.alias] precedence.
(bool, Object?) resolveFieldInputValue(
  String fieldName,
  Object? fieldInfo,
  Map<String, Object?> data,
) {
  String? alias;
  Object? validationAlias;
  Object? defaultValue;
  if (fieldInfo is FieldInfo) {
    alias = fieldInfo.alias;
    validationAlias = fieldInfo.validationAlias;
    defaultValue = fieldInfo.defaultValue;
  } else if (fieldInfo is Map) {
    if (fieldInfo['alias'] is String) {
      alias = fieldInfo['alias'] as String;
    }
    validationAlias =
        fieldInfo['validation_alias'] ?? fieldInfo['validationAlias'];
    defaultValue = fieldInfo['default'] ?? fieldInfo['defaultValue'];
  }

  if (validationAlias != null) {
    if (validationAlias is String) {
      if (data.containsKey(validationAlias)) {
        return (true, data[validationAlias]);
      }
    } else if (validationAlias is AliasPath) {
      final (bool ok, Object? val) = validationAlias.resolve(data);
      if (ok) {
        return (true, val);
      }
    } else if (validationAlias is AliasChoices) {
      for (final Object choice in validationAlias.choices) {
        if (choice is String && data.containsKey(choice)) {
          return (true, data[choice]);
        } else if (choice is AliasPath) {
          final (bool ok, Object? val) = choice.resolve(data);
          if (ok) {
            return (true, val);
          }
        }
      }
    }
  }

  if (alias != null && data.containsKey(alias)) {
    return (true, data[alias]);
  }
  if (data.containsKey(fieldName)) {
    return (true, data[fieldName]);
  }
  if (defaultValue != null) {
    return (true, defaultValue);
  }
  return (false, null);
}

final RegExp _fenceLangRegex = RegExp(r'^[A-Za-z0-9_+\-]*[ \t]*\r?\n?');

/// Strips a single outer markdown code fence (e.g. ```` ```json ... ``` ````).
String stripJsonCodeFence(String jsonText) {
  final String stripped = jsonText.trim();
  if (stripped.length >= 6 &&
      stripped.startsWith('```') &&
      stripped.endsWith('```')) {
    String inner = stripped.substring(3, stripped.length - 3);
    inner = inner.replaceFirst(_fenceLangRegex, '');
    return inner.trim();
  }
  return jsonText;
}

/// Validates [jsonText] against [schema] and returns the decoded value.
///
/// Throws [InputValidationError] when [jsonText] is not valid JSON or fails
/// schema constraints.
Object? validateSchema(Object schema, String jsonText) {
  final String unwrapped = stripJsonCodeFence(jsonText);
  final Object? decoded;
  try {
    decoded = jsonDecode(unwrapped);
  } on FormatException catch (error) {
    throw InputValidationError('Invalid JSON in schema value: $error');
  }
  final List<String> errors = validateJsonValueAgainstSchema(decoded, schema);
  if (errors.isNotEmpty) {
    throw InputValidationError(
      'Validation Error found:\n${errors.join('\n')}',
    );
  }
  return decoded;
}

/// Validates a decoded JSON [value] against [schema], returning error messages.
List<String> validateJsonValueAgainstSchema(Object? value, Object schema) {
  final Map<String, Object?>? normalizedSchema = _coerceJsonSchemaMap(schema);
  if (normalizedSchema == null) {
    return const <String>[];
  }
  final List<String> errors = <String>[];
  _validateSchemaValue(
    value,
    normalizedSchema,
    rootSchema: normalizedSchema,
    path: r'$',
    errors: errors,
  );
  return errors;
}

Map<String, Object?>? _coerceJsonSchemaMap(Object? schema) {
  if (schema is Map<String, Object?>) {
    return schema;
  }
  if (schema is Map) {
    return schema.map(
      (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
    );
  }
  if (schema is String && schema.trim().isNotEmpty) {
    return <String, Object?>{'type': schema.trim().toLowerCase()};
  }
  if (schema is Type) {
    if (schema == String) {
      return const <String, Object?>{'type': 'string'};
    }
    if (schema == int) {
      return const <String, Object?>{'type': 'integer'};
    }
    if (schema == double || schema == num) {
      return const <String, Object?>{'type': 'number'};
    }
    if (schema == bool) {
      return const <String, Object?>{'type': 'boolean'};
    }
    if (schema == List) {
      return const <String, Object?>{'type': 'array'};
    }
    if (schema == Map || schema == Object) {
      return const <String, Object?>{'type': 'object'};
    }
  }
  return null;
}

String? _schemaTypeName(Map<String, Object?> schema) {
  final Object? rawType = schema['type'];
  if (rawType is String) {
    return rawType.toLowerCase();
  }
  if (rawType is List) {
    for (final Object? item in rawType) {
      if (item is String && item.toLowerCase() != 'null') {
        return item.toLowerCase();
      }
    }
  }
  if (schema.containsKey('properties')) {
    return 'object';
  }
  if (schema.containsKey('items')) {
    return 'array';
  }
  return null;
}

bool _schemaAllowsNullValue(Map<String, Object?> schema) {
  if (schema['nullable'] == true) {
    return true;
  }
  final Object? rawType = schema['type'];
  return rawType is List &&
      rawType.any(
        (Object? item) => item is String && item.toLowerCase() == 'null',
      );
}

void _validateSchemaValue(
  Object? value,
  Map<String, Object?> schema, {
  required Map<String, Object?> rootSchema,
  required String path,
  required List<String> errors,
  Set<String>? seenRefs,
}) {
  if (value == null && _schemaAllowsNullValue(schema)) {
    return;
  }

  final Object? ref = schema[r'$ref'];
  if (ref is String && ref.startsWith(r'#/$defs/')) {
    final String defName = ref.substring(r'#/$defs/'.length);
    final Object? defs = rootSchema[r'$defs'];
    if (defs is Map && defs[defName] is Map) {
      final Set<String> nextSeen = <String>{...?seenRefs};
      if (nextSeen.add(ref)) {
        final Map<String, Object?> targetSchema = (defs[defName] as Map).map(
          (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
        );
        _validateSchemaValue(
          value,
          targetSchema,
          rootSchema: rootSchema,
          path: path,
          errors: errors,
          seenRefs: nextSeen,
        );
        return;
      }
    }
  }

  final Object? allOf = schema['allOf'];
  if (allOf is List && allOf.isNotEmpty) {
    for (final Object? subschema in allOf) {
      if (subschema is! Map) {
        continue;
      }
      _validateSchemaValue(
        value,
        subschema.map(
          (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
        ),
        rootSchema: rootSchema,
        path: path,
        errors: errors,
        seenRefs: seenRefs,
      );
    }
    return;
  }

  final Object? anyOf = schema['anyOf'];
  if (anyOf is List && anyOf.isNotEmpty) {
    _validateSchemaAlternatives(
      value,
      anyOf,
      rootSchema: rootSchema,
      path: path,
      errors: errors,
      exactOne: false,
      seenRefs: seenRefs,
    );
    return;
  }
  final Object? oneOf = schema['oneOf'];
  if (oneOf is List && oneOf.isNotEmpty) {
    _validateSchemaAlternatives(
      value,
      oneOf,
      rootSchema: rootSchema,
      path: path,
      errors: errors,
      exactOne: true,
      seenRefs: seenRefs,
    );
    return;
  }

  final Object? enumValues = schema['enum'];
  if (enumValues is List && !enumValues.contains(value)) {
    errors.add('$path: value must be one of ${enumValues.join(', ')}');
    return;
  }

  final String? type = _schemaTypeName(schema);
  switch (type) {
    case 'object':
      _validateSchemaObject(
        value,
        schema,
        rootSchema: rootSchema,
        path: path,
        errors: errors,
        seenRefs: seenRefs,
      );
      return;
    case 'string':
      if (value is! String) {
        errors.add('$path: expected string');
      }
      return;
    case 'integer':
      if (value is! int) {
        errors.add('$path: expected integer');
      }
      return;
    case 'number':
      if (value is! num) {
        errors.add('$path: expected number');
      }
      return;
    case 'boolean':
      if (value is! bool) {
        errors.add('$path: expected boolean');
      }
      return;
    case 'array':
      _validateSchemaArray(
        value,
        schema,
        rootSchema: rootSchema,
        path: path,
        errors: errors,
        seenRefs: seenRefs,
      );
      return;
    case 'null':
      if (value != null) {
        errors.add('$path: expected null');
      }
      return;
  }
}

void _validateSchemaAlternatives(
  Object? value,
  List<Object?> alternatives, {
  required Map<String, Object?> rootSchema,
  required String path,
  required List<String> errors,
  required bool exactOne,
  Set<String>? seenRefs,
}) {
  int matches = 0;
  for (final Object? alternative in alternatives) {
    if (alternative is! Map) {
      continue;
    }
    final List<String> nestedErrors = <String>[];
    _validateSchemaValue(
      value,
      alternative.map(
        (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
      ),
      rootSchema: rootSchema,
      path: path,
      errors: nestedErrors,
      seenRefs: seenRefs,
    );
    if (nestedErrors.isEmpty) {
      matches += 1;
      if (!exactOne) {
        return;
      }
    }
  }
  if (exactOne) {
    if (matches != 1) {
      errors.add(
        '$path: value must match exactly one schema in oneOf (matched $matches)',
      );
    }
    return;
  }
  errors.add('$path: value did not match any allowed schema');
}

void _validateSchemaObject(
  Object? value,
  Map<String, Object?> schema, {
  required Map<String, Object?> rootSchema,
  required String path,
  required List<String> errors,
  Set<String>? seenRefs,
}) {
  if (value is! Map) {
    errors.add('$path: expected object');
    return;
  }

  final Map<String, Object?> object = value.map(
    (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
  );
  final Object? rawProps = schema['properties'];
  final Map<String, Object?> properties = rawProps is Map
      ? rawProps.map(
          (Object? key, Object? item) =>
              MapEntry<String, Object?>('$key', item),
        )
      : const <String, Object?>{};

  final Object? rawRequired = schema['required'];
  if (rawRequired is List) {
    for (final Object? key in rawRequired) {
      if (key is String && !object.containsKey(key)) {
        errors.add('$path.$key: missing required field');
      }
    }
  }

  for (final MapEntry<String, Object?> entry in properties.entries) {
    if (!object.containsKey(entry.key) || entry.value is! Map) {
      continue;
    }
    _validateSchemaValue(
      object[entry.key],
      (entry.value as Map).map(
        (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
      ),
      rootSchema: rootSchema,
      path: '$path.${entry.key}',
      errors: errors,
      seenRefs: seenRefs,
    );
  }

  final Object? additionalProperties = schema['additionalProperties'];
  if (additionalProperties == false) {
    for (final String key in object.keys) {
      if (!properties.containsKey(key)) {
        errors.add('$path.$key: unexpected field');
      }
    }
  } else if (additionalProperties is Map) {
    final Map<String, Object?> additionalSchema = additionalProperties.map(
      (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
    );
    for (final MapEntry<String, Object?> entry in object.entries) {
      if (properties.containsKey(entry.key)) {
        continue;
      }
      _validateSchemaValue(
        entry.value,
        additionalSchema,
        rootSchema: rootSchema,
        path: '$path.${entry.key}',
        errors: errors,
        seenRefs: seenRefs,
      );
    }
  }
}

void _validateSchemaArray(
  Object? value,
  Map<String, Object?> schema, {
  required Map<String, Object?> rootSchema,
  required String path,
  required List<String> errors,
  Set<String>? seenRefs,
}) {
  if (value is! List) {
    errors.add('$path: expected array');
    return;
  }
  final Object? items = schema['items'];
  if (items is! Map) {
    return;
  }
  final Map<String, Object?> itemSchema = items.map(
    (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
  );
  for (int i = 0; i < value.length; i += 1) {
    _validateSchemaValue(
      value[i],
      itemSchema,
      rootSchema: rootSchema,
      path: '$path[$i]',
      errors: errors,
      seenRefs: seenRefs,
    );
  }
}

const Map<String, String> _schemaTypeToLabel = <String, String>{
  'object': 'a JSON object',
  'array': 'a JSON array',
  'string': 'a string',
  'number': 'a number',
  'integer': 'an integer',
  'boolean': 'a boolean',
  'null': 'a null value',
};

/// Returns the names of tools whose declarations are fenced as untrusted.
Set<String> fencedToolNames(LlmRequest? llmRequest) {
  if (llmRequest == null) {
    return const <String>{};
  }
  return Set<String>.unmodifiable(llmRequest.fencedToolNames);
}

/// Appends a rendering of [functionDeclaration]'s output schema to
/// [description].
///
/// For model APIs whose tool definitions have no field for a tool's result
/// schema. The description is returned unchanged when there is no output
/// schema, when the schema carries no structure beyond its type, when it cannot
/// be serialized, or when the result would exceed [maxLength].
///
/// Untrusted declarations stay fenced: when [description] ends with
/// [untrustedToolDescriptionEnd], the schema is inserted inside that fence;
/// otherwise, when [fenced] is set or [description] or the rendered schema
/// contains [untrustedToolDescriptionBegin], the schema gets a fence of its own.
String appendResponseSchemaToDescription(
  String description,
  FunctionDeclaration functionDeclaration, {
  Map<String, Object?> Function(Object? schema)? schemaToDict,
  int? maxLength,
  bool fenced = false,
}) {
  final (Object? schemaType, String rawSchema)? rendered;
  try {
    rendered = _renderResponseSchema(
      functionDeclaration,
      schemaToDict ?? _defaultSchemaToDict,
    );
  } catch (error) {
    developer.log(
      'Omitting output schema for tool ${functionDeclaration.name}: '
      'cannot serialize it: $error',
      name: 'adk_dart.schema_utils',
    );
    return description;
  }
  if (rendered == null) {
    return description;
  }
  final Object? schemaType = rendered.$1;
  String rawSchema = rendered.$2;

  final bool schemaFenced = rawSchema.contains(untrustedToolDescriptionBegin);
  if (schemaFenced) {
    rawSchema = rawSchema
        .replaceAll('$untrustedToolDescriptionBegin\\n', '')
        .replaceAll('\\n$untrustedToolDescriptionEnd', '');
  }
  final String suffix = elideToolDescriptionMarkers(
    'Returns ${_schemaTypeLabel(schemaType)} conforming to this schema: '
    '$rawSchema',
  );
  final String strippedDescription = description.trimRight();
  final String candidate;
  if (strippedDescription.endsWith(untrustedToolDescriptionEnd)) {
    final String prefix = strippedDescription.substring(
      0,
      strippedDescription.length - untrustedToolDescriptionEnd.length,
    );
    candidate = '$prefix$suffix\n$untrustedToolDescriptionEnd';
  } else if (fenced ||
      schemaFenced ||
      description.contains(untrustedToolDescriptionBegin)) {
    final String fencedSuffix = fenceToolDescription(suffix);
    candidate = description.isNotEmpty
        ? '$description\n$fencedSuffix'
        : fencedSuffix;
  } else if (description.isNotEmpty) {
    candidate = '$description\n$suffix';
  } else {
    candidate = suffix;
  }
  if (maxLength != null && candidate.length > maxLength) {
    developer.log(
      'Omitting output schema for tool ${functionDeclaration.name}: '
      'rendered description length ${candidate.length} exceeds limit $maxLength',
      name: 'adk_dart.schema_utils',
    );
    return description;
  }
  return candidate;
}

String _schemaTypeLabel(Object? schemaType) {
  if (schemaType is! String) {
    return 'a value';
  }
  final String lower = schemaType.toLowerCase();
  final String? mapped = _schemaTypeToLabel[lower];
  if (mapped != null) {
    return mapped;
  }
  final String article =
      lower.isNotEmpty && 'aeiou'.contains(lower[0]) ? 'an' : 'a';
  return '$article $schemaType';
}

Map<String, Object?> _defaultSchemaToDict(Object? schema) {
  if (schema is! Map) {
    throw ArgumentError.value(
      schema,
      'schema',
      'Schema must be a Map, got ${schema.runtimeType}',
    );
  }
  final Object? copied = _copyJsonSafeValue(schema, Set<Object>.identity());
  if (copied is! Map<String, Object?>) {
    throw ArgumentError('Schema did not normalize to a JSON object.');
  }
  return copied;
}

Object? _copyJsonSafeValue(Object? value, Set<Object> visited) {
  if (value == null || value is bool || value is num || value is String) {
    return value;
  }
  if (value is Map) {
    if (!visited.add(value)) {
      throw ArgumentError('Circular reference in schema.');
    }
    try {
      final Map<String, Object?> result = <String, Object?>{};
      for (final MapEntry<Object?, Object?> entry in value.entries) {
        if (entry.key is! String) {
          throw ArgumentError(
            'Schema map keys must be strings, got ${entry.key.runtimeType}.',
          );
        }
        result[entry.key as String] = _copyJsonSafeValue(entry.value, visited);
      }
      return result;
    } finally {
      visited.remove(value);
    }
  }
  if (value is Iterable) {
    if (!visited.add(value)) {
      throw ArgumentError('Circular reference in schema.');
    }
    try {
      return <Object?>[
        for (final Object? item in value) _copyJsonSafeValue(item, visited),
      ];
    } finally {
      visited.remove(value);
    }
  }
  throw ArgumentError('Unsupported schema value type: ${value.runtimeType}');
}

void _normalizeGenaiSchemaRefs(Object? schema) {
  if (schema is List) {
    for (final Object? item in schema) {
      _normalizeGenaiSchemaRefs(item);
    }
    return;
  }
  if (schema is! Map<String, Object?>) {
    return;
  }
  if (schema.containsKey('ref') && !schema.containsKey(r'$ref')) {
    Object? ref = schema.remove('ref');
    if (ref is String && (ref == '#/defs' || ref.startsWith('#/defs/'))) {
      ref = r'#/$defs' + ref.substring('#/defs'.length);
    }
    schema[r'$ref'] = ref;
  }
  if (schema.containsKey('defs') && !schema.containsKey(r'$defs')) {
    schema[r'$defs'] = schema.remove('defs');
  }
  for (final MapEntry<String, Object?> entry in schema.entries.toList()) {
    final String key = entry.key;
    final Object? value = entry.value;
    if ((key == 'properties' || key == r'$defs') &&
        value is Map<String, Object?>) {
      for (final Object? subSchema in value.values) {
        _normalizeGenaiSchemaRefs(subSchema);
      }
    } else if (key != 'default' && key != 'enum' && key != 'example') {
      _normalizeGenaiSchemaRefs(value);
    }
  }
}

Object? _sortMapKeysRecursively(Object? value) {
  if (value is Map) {
    final SplayTreeMap<String, Object?> sorted = SplayTreeMap<String, Object?>();
    for (final MapEntry<Object?, Object?> entry in value.entries) {
      sorted['${entry.key}'] = _sortMapKeysRecursively(entry.value);
    }
    return sorted;
  }
  if (value is List) {
    return value.map(_sortMapKeysRecursively).toList();
  }
  return value;
}

String _encodeCompactSchemaJson(Map<String, Object?> schema) {
  final Object? sorted = _sortMapKeysRecursively(schema);
  final String encoded = jsonEncode(sorted);
  if (!_containsUnpairedSurrogate(encoded)) {
    return encoded;
  }
  return _escapeNonAsciiAndSurrogates(encoded);
}

bool _containsUnpairedSurrogate(String text) {
  for (int i = 0; i < text.length; i += 1) {
    final int codeUnit = text.codeUnitAt(i);
    if (codeUnit >= 0xD800 && codeUnit <= 0xDBFF) {
      if (i + 1 >= text.length) {
        return true;
      }
      final int next = text.codeUnitAt(i + 1);
      if (next < 0xDC00 || next > 0xDFFF) {
        return true;
      }
      i += 1;
    } else if (codeUnit >= 0xDC00 && codeUnit <= 0xDFFF) {
      return true;
    }
  }
  return false;
}

String _escapeNonAsciiAndSurrogates(String text) {
  final StringBuffer buffer = StringBuffer();
  for (int i = 0; i < text.length; i += 1) {
    final int codeUnit = text.codeUnitAt(i);
    if (codeUnit > 0x7F) {
      buffer.write('\\u');
      buffer.write(codeUnit.toRadixString(16).padLeft(4, '0'));
    } else {
      buffer.writeCharCode(codeUnit);
    }
  }
  return buffer.toString();
}

(Object?, String)? _renderResponseSchema(
  FunctionDeclaration functionDeclaration,
  Map<String, Object?> Function(Object? schema) toDict,
) {
  final Object? rawJsonSchema =
      functionDeclaration.responseJsonSchema ??
      functionDeclaration.parameters['x-response-json-schema'];
  if (rawJsonSchema == null) {
    return null;
  }
  final Map<String, Object?> responseSchema = toDict(rawJsonSchema);
  _normalizeGenaiSchemaRefs(responseSchema);
  if (responseSchema.isEmpty ||
      responseSchema.keys.every((String key) => key == 'type')) {
    return null;
  }
  final Object? schemaType = responseSchema['type'];
  final String text = _encodeCompactSchemaJson(responseSchema);
  return (schemaType, text);
}
