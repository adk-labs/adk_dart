/// Tool used to set final structured model responses.
library;

import '../models/llm_request.dart';
import '../utils/function_call_names.dart';
import '../utils/schema_utils.dart';
import 'base_tool.dart';
import 'tool_context.dart';

/// Tool used when output schema must coexist with other tools.
class SetModelResponseTool extends BaseTool {
  /// Creates a tool that captures the final structured model response.
  SetModelResponseTool(this.outputSchema)
    : super(
        name: setModelResponseFunctionCallName,
        description:
            'Set the final structured model response. Use this for the final answer.',
      );

  /// Output schema used to build the tool declaration parameters.
  final Object outputSchema;

  @override
  FunctionDeclaration? getDeclaration() {
    final Object parameters = _normalizeParameters(outputSchema);
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: parameters is Map<String, dynamic>
          ? parameters
          : <String, dynamic>{
              'type': 'object',
              'properties': <String, dynamic>{
                'response': <String, dynamic>{'type': 'string'},
              },
            },
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Object? result;
    if (outputSchema is Map) {
      final Map<Object?, Object?> schemaMap = outputSchema as Map;
      final Object? rawType = schemaMap['type'];
      String? schemaType;
      if (rawType is String) {
        schemaType = rawType.toLowerCase();
      } else if (rawType is List) {
        for (final Object? entry in rawType) {
          if (entry is String && entry.toLowerCase() != 'null') {
            schemaType = entry.toLowerCase();
            break;
          }
        }
      }
      final bool isObjectSchema =
          schemaType == 'object' ||
          (schemaType == null && schemaMap.containsKey('properties'));
      if (isObjectSchema) {
        result = _normalizeResponseArgs(args, outputSchema);
      } else {
        result = args.containsKey('response') ? args['response'] : args;
      }
    } else {
      result = args.containsKey('response')
          ? args['response']
          : _normalizeResponseArgs(args, outputSchema);
    }

    final List<String> errors = validateJsonValueAgainstSchema(
      result,
      outputSchema,
    );
    if (errors.isNotEmpty) {
      return <String, String>{
        'error':
            'Validation Error found:\n${errors.join('\n')}\n'
            'Recall the set_model_response function correctly, fix the '
            'errors, and call it again with all required fields using the '
            'correct types.',
      };
    }

    toolContext.actions.setModelResponse = result;
    return result;
  }

  Map<String, dynamic> _normalizeResponseArgs(
    Map<String, dynamic> args,
    Object schema,
  ) {
    final Map<String, dynamic> normalized = Map<String, dynamic>.from(args);
    if (schema is! Map) {
      return normalized;
    }
    final Object? rawProps = schema['properties'];
    if (rawProps is! Map) {
      return normalized;
    }
    for (final MapEntry<Object?, Object?> entry in rawProps.entries) {
      final String propKey = '${entry.key}';
      final Object? propSchema = entry.value;
      if (propSchema is! Map) {
        continue;
      }
      final String? alias =
          (propSchema['alias'] ??
                  propSchema['validation_alias'] ??
                  propSchema['serialization_alias'])
              as String?;
      final String? fieldName = propSchema['field_name'] as String?;
      if (alias != null &&
          alias.isNotEmpty &&
          alias != propKey &&
          normalized.containsKey(alias) &&
          !normalized.containsKey(propKey)) {
        normalized[propKey] = normalized.remove(alias);
      } else if (fieldName != null &&
          fieldName.isNotEmpty &&
          fieldName != propKey &&
          normalized.containsKey(propKey) &&
          !normalized.containsKey(fieldName)) {
        normalized[fieldName] = normalized.remove(propKey);
      }
    }
    return normalized;
  }

  Object _normalizeParameters(Object schema) {
    if (schema is Map<String, dynamic>) {
      return _deepCopySchema(schema);
    }
    if (schema is Map) {
      final Map<String, dynamic> converted = <String, dynamic>{
        for (final MapEntry<Object?, Object?> entry in schema.entries)
          if (entry.key is String) entry.key as String: entry.value,
      };
      return _deepCopySchema(converted);
    }
    return <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'response': <String, dynamic>{
          'type': 'string',
          'description': 'The model response payload.',
        },
      },
      'required': <String>['response'],
    };
  }

  Map<String, dynamic> _deepCopySchema(Map<String, dynamic> schema) {
    final Map<String, dynamic> copy = <String, dynamic>{};
    for (final MapEntry<String, dynamic> entry in schema.entries) {
      final Object? value = entry.value;
      if (value is Map<String, dynamic>) {
        copy[entry.key] = _deepCopySchema(value);
      } else if (value is Map) {
        copy[entry.key] = _deepCopySchema(
          value.map((Object? k, Object? v) => MapEntry('$k', v)),
        );
      } else if (value is List) {
        copy[entry.key] = value.map((Object? item) {
          if (item is Map<String, dynamic>) {
            return _deepCopySchema(item);
          } else if (item is Map) {
            return _deepCopySchema(
              item.map((Object? k, Object? v) => MapEntry('$k', v)),
            );
          }
          return item;
        }).toList();
      } else {
        copy[entry.key] = value;
      }
    }
    return copy;
  }
}
