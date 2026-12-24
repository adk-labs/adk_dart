// dart:mirrors is only compiled on Dart VM (`if (dart.library.mirrors)`),
// while Flutter's sky_engine analyzer embedder hides it statically.
// ignore_for_file: uri_does_not_exist, undefined_class, undefined_function
// ignore_for_file: type_test_with_undefined_name, undefined_identifier
// ignore_for_file: dead_code

/// Dart VM `dart:mirrors` implementation for `FunctionTool` signature reflection.
library;

// ignore: deprecated_member_use
import 'dart:mirrors';

import '../agents/live_request_queue.dart';
import '../agents/readonly_context.dart';
import '../models/llm_request.dart';
import '_function_parameter_parse_util.dart';
import '_function_reflection_types.dart';
import 'tool_context.dart';

const Set<String> _catchAllBagParamNames = <String>{
  '_',
  'args',
  'arguments',
  'params',
  'input',
  'payload',
};

/// Returns the non-anonymous Dart function name for [func], or `null`.
String? reflectFunctionName(Function func) {
  try {
    final InstanceMirror mirror = reflect(func);
    if (mirror is! ClosureMirror) {
      return null;
    }
    final String raw = MirrorSystem.getName(mirror.function.simpleName).trim();
    if (raw.isEmpty ||
        raw == 'call' ||
        raw.startsWith('<') ||
        raw.contains('anonymous')) {
      return null;
    }
    return raw;
  } on Object {
    return null;
  }
}

/// Reflects [func]'s parameters into a JSON-serializable [FunctionDeclaration]
/// and invocation metadata.
ReflectedFunctionSignature? reflectFunctionSignature({
  required Function func,
  required String? explicitName,
  required String description,
  required List<String> toolContextParamNames,
}) {
  try {
    final InstanceMirror instanceMirror = reflect(func);
    if (instanceMirror is! ClosureMirror) {
      return null;
    }
    final MethodMirror methodMirror = instanceMirror.function;
    final String? inferredName = reflectFunctionName(func);
    final ({Set<String> requiredNamed, Set<String> nullableNamed}) namedMeta =
        _parseNamedParamModifiers(func.runtimeType.toString());

    final ClassMirror toolContextMirror = reflectClass(ToolContext);
    final ClassMirror readonlyContextMirror = reflectClass(ReadonlyContext);
    final ClassMirror liveQueueMirror = reflectClass(LiveRequestQueue);

    final List<ReflectedParameter> allParams = <ReflectedParameter>[];
    final List<({ParameterMirror mirror, String name, int index})>
    userParamMirrors = <({ParameterMirror mirror, String name, int index})>[];

    for (final ParameterMirror param in methodMirror.parameters) {
      final String paramName = MirrorSystem.getName(param.simpleName);
      final TypeMirror paramType = param.type;

      final bool isDynamic = paramType.qualifiedName == #dynamic;
      final bool isToolContext =
          toolContextParamNames.contains(paramName) ||
          (!isDynamic &&
              (paramType.isSubtypeOf(toolContextMirror) ||
                  paramType.isSubtypeOf(readonlyContextMirror)));
      final bool isInputStream =
          paramName == 'inputStream' ||
          (!isDynamic && paramType.isSubtypeOf(liveQueueMirror));

      if (isToolContext || isInputStream) {
        allParams.add(
          ReflectedParameter(
            name: paramName,
            isNamed: param.isNamed,
            isRequired: false,
            isToolContext: isToolContext,
            isInputStream: isInputStream,
            schema: const <String, dynamic>{},
          ),
        );
        continue;
      }

      final int slotIndex = allParams.length;
      allParams.add(
        ReflectedParameter(
          name: paramName,
          isNamed: param.isNamed,
          isRequired: false,
          isToolContext: false,
          isInputStream: false,
          schema: const <String, dynamic>{},
        ),
      );
      userParamMirrors.add((mirror: param, name: paramName, index: slotIndex));
    }

    // Preserve backwards compatibility for catch-all bag callbacks like
    // `(_) => 1` or `(Map<String, dynamic> args) => ...`.
    if (userParamMirrors.length == 1 && !userParamMirrors.first.mirror.isNamed) {
      final ParameterMirror onlyParam = userParamMirrors.first.mirror;
      final String onlyName = userParamMirrors.first.name;
      if (_isWildcardParamName(onlyName) ||
          (_isBagType(onlyParam.type) &&
              _catchAllBagParamNames.contains(onlyName))) {
        return null;
      }
    }

    final Map<String, dynamic> properties = <String, dynamic>{};
    final List<String> requiredParams = <String>[];
    final Map<String, List<Enum>> enumValueLookup = <String, List<Enum>>{};
    final Map<String, List<Enum>> itemEnumValueLookup =
        <String, List<Enum>>{};
    final Map<String, String> isoDateTimeTypes = <String, String>{};

    for (final ({ParameterMirror mirror, String name, int index}) entry
        in userParamMirrors) {
      final ParameterMirror param = entry.mirror;
      final String paramName = entry.name;
      final bool isRequired = param.isNamed
          ? namedMeta.requiredNamed.contains(paramName)
          : !param.isOptional;
      final bool isNullable = param.isNamed
          ? namedMeta.nullableNamed.contains(paramName)
          : false;

      final ({
        Map<String, dynamic> schema,
        List<Enum>? enumValues,
        List<Enum>? itemEnumValues,
      })
      typeInfo = _typeMirrorToSchema(param.type);
      final Map<String, dynamic> propSchema = Map<String, dynamic>.of(
        typeInfo.schema,
      );

      if (param.hasDefaultValue && param.defaultValue?.hasReflectee == true) {
        final Object? defaultVal = param.defaultValue!.reflectee;
        if (defaultVal == null ||
            defaultVal is String ||
            defaultVal is num ||
            defaultVal is bool) {
          propSchema['default'] = defaultVal;
        } else if (defaultVal is Enum) {
          propSchema['default'] = renderEnumMembers(defaultVal);
        } else if (defaultVal is List || defaultVal is Set || defaultVal is Map) {
          propSchema['default'] = renderEnumMembers(defaultVal);
        }
      }

      if (isNullable && !isRequired) {
        propSchema['nullable'] = true;
      }

      properties[paramName] = propSchema;
      if (isRequired) {
        requiredParams.add(paramName);
      }
      if (typeInfo.enumValues != null) {
        enumValueLookup[paramName] = typeInfo.enumValues!;
      }
      if (typeInfo.itemEnumValues != null) {
        itemEnumValueLookup[paramName] = typeInfo.itemEnumValues!;
      }
      final Object? format = typeInfo.schema['format'];
      if (format == 'date-time' || format == 'duration') {
        isoDateTimeTypes[paramName] = format as String;
      }

      allParams[entry.index] = ReflectedParameter(
        name: paramName,
        isNamed: param.isNamed,
        isRequired: isRequired,
        isToolContext: false,
        isInputStream: false,
        schema: propSchema,
        enumValues: typeInfo.enumValues,
        itemEnumValues: typeInfo.itemEnumValues,
      );
    }

    final Map<String, dynamic> parameters = properties.isEmpty
        ? <String, dynamic>{}
        : <String, dynamic>{
            'type': 'object',
            'properties': properties,
            if (requiredParams.isNotEmpty) 'required': requiredParams,
          };

    final String resolvedName =
        (explicitName != null && explicitName.trim().isNotEmpty)
        ? explicitName
        : (inferredName ?? 'function_tool');

    return ReflectedFunctionSignature(
      inferredName: inferredName,
      parameters: allParams,
      declaration: FunctionDeclaration(
        name: resolvedName,
        description: description,
        parameters: parameters,
      ),
      enumValueLookup: enumValueLookup,
      itemEnumValueLookup: itemEnumValueLookup,
      isoDateTimeTypes: isoDateTimeTypes,
    );
  } on Object {
    return null;
  }
}

bool _isWildcardParamName(String name) =>
    name == '_' || name.startsWith('_#wc');

bool _isBagType(TypeMirror type) {
  if (type.qualifiedName == #dynamic) {
    return true;
  }
  final String simple = MirrorSystem.getName(type.simpleName);
  return simple == 'Object' || simple == 'Map' || simple == 'dynamic';
}

({
  Map<String, dynamic> schema,
  List<Enum>? enumValues,
  List<Enum>? itemEnumValues,
})
_typeMirrorToSchema(TypeMirror type) {
  if (type is ClassMirror && type.isEnum) {
    final List<Enum> values = _readEnumValues(type);
    return (
      schema: <String, dynamic>{
        'type': 'string',
        if (values.isNotEmpty)
          'enum': values.map((Enum value) => renderEnumMembers(value)).toList(),
      },
      enumValues: values.isEmpty ? null : values,
      itemEnumValues: null,
    );
  }

  final String simple = MirrorSystem.getName(type.simpleName);
  switch (simple) {
    case 'String':
      return (
        schema: <String, dynamic>{'type': 'string'},
        enumValues: null,
        itemEnumValues: null,
      );
    case 'int':
      return (
        schema: <String, dynamic>{'type': 'integer'},
        enumValues: null,
        itemEnumValues: null,
      );
    case 'double':
    case 'num':
      return (
        schema: <String, dynamic>{'type': 'number'},
        enumValues: null,
        itemEnumValues: null,
      );
    case 'bool':
      return (
        schema: <String, dynamic>{'type': 'boolean'},
        enumValues: null,
        itemEnumValues: null,
      );
    case 'DateTime':
      return (
        schema: <String, dynamic>{'type': 'string', 'format': 'date-time'},
        enumValues: null,
        itemEnumValues: null,
      );
    case 'Duration':
      return (
        schema: <String, dynamic>{'type': 'string', 'format': 'duration'},
        enumValues: null,
        itemEnumValues: null,
      );
    case 'List':
    case 'Set':
    case 'Iterable':
      Map<String, dynamic>? itemSchema;
      List<Enum>? itemEnumValues;
      if (type is ClassMirror && type.typeArguments.isNotEmpty) {
        final ({
          Map<String, dynamic> schema,
          List<Enum>? enumValues,
          List<Enum>? itemEnumValues,
        })
        itemInfo = _typeMirrorToSchema(type.typeArguments.first);
        if (itemInfo.schema.isNotEmpty) {
          itemSchema = itemInfo.schema;
        }
        itemEnumValues = itemInfo.enumValues;
      }
      return (
        schema: <String, dynamic>{
          'type': 'array',
          'items': ?itemSchema,
        },
        enumValues: null,
        itemEnumValues: itemEnumValues,
      );
    case 'Map':
      return (
        schema: <String, dynamic>{'type': 'object'},
        enumValues: null,
        itemEnumValues: null,
      );
    default:
      return (
        schema: <String, dynamic>{},
        enumValues: null,
        itemEnumValues: null,
      );
  }
}

List<Enum> _readEnumValues(ClassMirror enumMirror) {
  try {
    final Object? raw = enumMirror.getField(#values).reflectee;
    if (raw is List) {
      return raw.whereType<Enum>().toList(growable: false);
    }
  } on Object {
    // Ignore enum classes that fail reflective lookup.
  }
  return const <Enum>[];
}

({Set<String> requiredNamed, Set<String> nullableNamed})
_parseNamedParamModifiers(String runtimeTypeString) {
  final Set<String> requiredNamed = <String>{};
  final Set<String> nullableNamed = <String>{};
  final int arrowIdx = runtimeTypeString.lastIndexOf('=>');
  final String paramSection = arrowIdx >= 0
      ? runtimeTypeString.substring(0, arrowIdx)
      : runtimeTypeString;
  final int openBrace = paramSection.lastIndexOf('{');
  final int closeBrace = paramSection.lastIndexOf('}');
  if (openBrace < 0 || closeBrace <= openBrace) {
    return (requiredNamed: requiredNamed, nullableNamed: nullableNamed);
  }
  final String namedBody = paramSection.substring(openBrace + 1, closeBrace);
  for (final String rawSegment in _splitTopLevelCommas(namedBody)) {
    final String segment = rawSegment.trim();
    if (segment.isEmpty) {
      continue;
    }
    final List<String> tokens = segment.split(RegExp(r'\s+'));
    if (tokens.isEmpty) {
      continue;
    }
    final String paramName = tokens.last.trim();
    if (tokens.first == 'required') {
      requiredNamed.add(paramName);
    }
    if (tokens.length >= 2) {
      final String typePart = tokens
          .sublist(tokens.first == 'required' ? 1 : 0, tokens.length - 1)
          .join(' ');
      if (typePart.endsWith('?')) {
        nullableNamed.add(paramName);
      }
    }
  }
  return (requiredNamed: requiredNamed, nullableNamed: nullableNamed);
}

List<String> _splitTopLevelCommas(String text) {
  final List<String> parts = <String>[];
  int angleDepth = 0;
  int parenDepth = 0;
  int start = 0;
  for (int i = 0; i < text.length; i += 1) {
    final String ch = text[i];
    if (ch == '<') {
      angleDepth += 1;
    } else if (ch == '>' && angleDepth > 0) {
      angleDepth -= 1;
    } else if (ch == '(') {
      parenDepth += 1;
    } else if (ch == ')' && parenDepth > 0) {
      parenDepth -= 1;
    } else if (ch == ',' && angleDepth == 0 && parenDepth == 0) {
      parts.add(text.substring(start, i));
      start = i + 1;
    }
  }
  if (start < text.length) {
    parts.add(text.substring(start));
  }
  return parts;
}
