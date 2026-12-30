/// OpenAPI specification parser and endpoint metadata models.
library;

import 'dart:convert';
import 'dart:developer' as developer;

import '../../_gemini_schema_util.dart';
import '../../../auth/auth_credential.dart';
import '../../../auth/auth_schemes.dart';
import '../common/common.dart';
import '../auth/auth_helpers.dart';
import 'operation_parser.dart';

const Set<String> _validSchemaTypes = <String>{
  'array',
  'boolean',
  'integer',
  'null',
  'number',
  'object',
  'string',
};

const Set<String> _schemaContainerKeys = <String>{'schema', 'schemas'};

const Set<String> _schemaMapKeys = <String>{
  r'$defs',
  'definitions',
  'dependentSchemas',
  'patternProperties',
  'properties',
};

const Set<String> _schemaListKeys = <String>{
  'allOf',
  'anyOf',
  'oneOf',
  'prefixItems',
};

const Set<String> _nestedSchemaKeys = <String>{
  'additionalItems',
  'additionalProperties',
  'contains',
  'contentSchema',
  'else',
  'if',
  'items',
  'not',
  'propertyNames',
  'then',
  'unevaluatedItems',
  'unevaluatedProperties',
};

const Set<String> _instanceValueKeys = <String>{'example', 'examples'};

const Set<String> _namedMapKeys = <String>{
  'callbacks',
  'content',
  'encoding',
  'headers',
  'links',
  'parameters',
  'pathItems',
  'requestBodies',
  'responses',
  'webhooks',
};

enum _SchemaPosition { other, schema, schemaMap, schemaList, nameMap, value }

const Set<String> _allowedHttpMethods = <String>{
  'get',
  'post',
  'put',
  'delete',
  'patch',
  'head',
  'options',
  'trace',
};

/// Optional warning sink for OpenAPI server variable substitution tests.
void Function(String message)? openapiServerWarningSinkForTesting;

final RegExp _serverVariablePattern = RegExp(r'\{([^{}]+)\}');

String _serverUrl(String url, Object? variables) {
  final Map<Object?, Object?> varMap = variables is Map
      ? variables
      : const <Object?, Object?>{};
  return url.replaceAllMapped(_serverVariablePattern, (Match match) {
    final String name = match.group(1)!;
    final Object? variable = varMap[name];
    final Object? defaultValue = variable is Map ? variable['default'] : null;
    if (defaultValue != null) {
      return '$defaultValue';
    }
    final String reason;
    if (variable == null) {
      reason = 'no server variable defines it';
    } else if (variable is! Map) {
      reason = 'its server variable is not an object';
    } else {
      reason = 'its server variable has no default';
    }
    final String warning =
        'Cannot fill placeholder ${jsonEncode(match.group(0)!)} in server URL '
        '${jsonEncode(url)}: $reason. Requests will be sent to the URL with '
        'the placeholder unfilled.';
    if (openapiServerWarningSinkForTesting != null) {
      openapiServerWarningSinkForTesting!(warning);
    } else {
      developer.log(
        warning,
        name: 'adk_dart.openapi_spec_parser',
        level: 900,
      );
    }
    return match.group(0)!;
  });
}

String? _firstServerUrl(Object? servers) {
  if (servers is! List || servers.isEmpty) {
    return null;
  }
  final Object? first = servers.first;
  if (first is! Map) {
    return null;
  }
  final Object? url = first['url'];
  if (url is! String || url.isEmpty) {
    return null;
  }
  return _serverUrl(url, first['variables']);
}

String _resolveServerUrl(Object? servers, String enclosingUrl) {
  final String? url = _firstServerUrl(servers);
  if (url == null) {
    return enclosingUrl;
  }
  try {
    final Uri? enclosingUri = enclosingUrl.isEmpty
        ? null
        : Uri.tryParse(enclosingUrl);
    final Uri resolvedUri = enclosingUri != null
        ? enclosingUri.resolve(url)
        : Uri.parse(url);
    final String enclosingScheme = enclosingUri?.scheme.toLowerCase() ?? '';
    final String resolvedScheme = resolvedUri.scheme.toLowerCase();
    if (enclosingScheme == 'https' && resolvedScheme != 'https') {
      return enclosingUrl;
    }
    return resolvedUri.toString();
  } on FormatException {
    return enclosingUrl;
  }
}

/// Endpoint metadata resolved from an OpenAPI path/method entry.
class OperationEndpoint {
  /// Creates an HTTP endpoint description for an OpenAPI operation.
  OperationEndpoint({
    required this.baseUrl,
    required this.path,
    required this.method,
  });

  /// The server base URL.
  final String baseUrl;

  /// The path template of the operation.
  final String path;

  /// The HTTP method in lowercase form.
  final String method;

  /// A JSON map representation of this endpoint.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'base_url': baseUrl,
      'path': path,
      'method': method,
    };
  }

  /// Creates an [OperationEndpoint] from serialized [value].
  factory OperationEndpoint.fromJson(Object? value) {
    final Map<String, Object?> data = _readMap(value);
    return OperationEndpoint(
      baseUrl:
          _readString(data['base_url']) ?? _readString(data['baseUrl']) ?? '',
      path: _readString(data['path']) ?? '',
      method: _readString(data['method']) ?? '',
    );
  }
}

/// Fully parsed OpenAPI operation model used to build ADK tools.
class ParsedOperation {
  /// Creates a parsed OpenAPI operation model.
  ParsedOperation({
    required this.name,
    required this.description,
    required this.endpoint,
    required this.operation,
    required this.parameters,
    required this.returnValue,
    this.authScheme,
    this.authCredential,
    this.additionalContext,
  });

  /// The generated function name for this operation.
  final String name;

  /// The operation description used by tools.
  final String description;

  /// The resolved endpoint metadata.
  final OperationEndpoint endpoint;

  /// The normalized raw operation object from the OpenAPI document.
  final Map<String, Object?> operation;

  /// Parsed input parameters for this operation.
  final List<ApiParameter> parameters;

  /// Parsed return schema for this operation.
  final ApiParameter returnValue;

  /// The resolved authentication scheme, when available.
  final Object? authScheme;

  /// Optional credential instance bound to the operation.
  final AuthCredential? authCredential;

  /// Additional operation context captured during parsing.
  final Object? additionalContext;

  /// A JSON map representation of this parsed operation.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'name': name,
      'description': description,
      'endpoint': endpoint.toJson(),
      'operation': operation,
      'parameters': parameters
          .map((ApiParameter parameter) => parameter.toJson())
          .toList(growable: false),
      'return_value': returnValue.toJson(),
      if (authScheme != null) 'auth_scheme': _authSchemeToJson(authScheme),
      if (authCredential != null) 'auth_credential': authCredential,
      if (additionalContext != null) 'additional_context': additionalContext,
    };
  }

  /// Creates a [ParsedOperation] from serialized [value].
  factory ParsedOperation.fromJson(Object? value) {
    final Map<String, Object?> data = _readMap(value);
    final List<ApiParameter> parsedParameters = _readList(
      data['parameters'],
    ).map(_apiParameterFromObject).toList(growable: false);

    final ApiParameter parsedReturn = _apiParameterFromObject(
      data['return_value'] ?? data['returnValue'],
    );

    final Object? rawAuthScheme = data['auth_scheme'] ?? data['authScheme'];

    return ParsedOperation(
      name: _readString(data['name']) ?? '',
      description: _readString(data['description']) ?? '',
      endpoint: OperationEndpoint.fromJson(data['endpoint']),
      operation: _readMap(data['operation']),
      parameters: parsedParameters,
      returnValue: parsedReturn,
      authScheme: rawAuthScheme is Map<String, Object?>
          ? dictToAuthScheme(rawAuthScheme)
          : rawAuthScheme,
      authCredential: _readAuthCredential(
        data['auth_credential'] ?? data['authCredential'],
      ),
      additionalContext:
          data['additional_context'] ?? data['additionalContext'],
    );
  }
}

/// Parser that converts OpenAPI documents into [ParsedOperation] entries.
class OpenApiSpecParser {
  /// Creates an OpenAPI parser.
  OpenApiSpecParser({
    this.preservePropertyNames = false,
    this.externalDocuments = const <String, Map<String, Object?>>{},
  });

  /// Whether parameter/property names should keep their source casing.
  final bool preservePropertyNames;

  /// External referenced OpenAPI / JSON Schema documents mapped by URL or relative path.
  final Map<String, Map<String, Object?>> externalDocuments;

  /// Parses [openapiSpecDict] into normalized [ParsedOperation] values.
  List<ParsedOperation> parse(Map<String, Object?> openapiSpecDict) {
    final Map<String, Object?> resolved = _resolveReferences(openapiSpecDict);
    final Map<String, Object?> sanitized = sanitizeSchemaTypes(resolved);
    return _collectOperations(sanitized);
  }

  List<ParsedOperation> _collectOperations(Map<String, Object?> openapiSpec) {
    final List<ParsedOperation> operations = <ParsedOperation>[];

    final String rootBaseUrl = _firstServerUrl(openapiSpec['servers']) ?? '';

    String? globalSchemeName;
    final Map<String, Object?> globalSecurity = _readMap(
      _readList(openapiSpec['security']).firstOrNull,
    );
    if (globalSecurity.isNotEmpty) {
      globalSchemeName = globalSecurity.keys.first;
    }

    final Map<String, Object?> components = _readMap(openapiSpec['components']);
    final Map<String, Object?> authSchemes = _readMap(
      components['securitySchemes'] ?? components['security_schemes'],
    );

    final Map<String, Object?> paths = _readMap(openapiSpec['paths']);
    for (final MapEntry<String, Object?> pathEntry in paths.entries) {
      final Map<String, Object?> pathObject = _readMap(pathEntry.value);
      final String pathBaseUrl = _resolveServerUrl(
        pathObject['servers'],
        rootBaseUrl,
      );
      final List<Object?> pathParameters = _readList(pathObject['parameters']);

      for (final MapEntry<String, Object?> opEntry in pathObject.entries) {
        final String method = opEntry.key.toLowerCase();
        if (!_allowedHttpMethods.contains(method)) {
          continue;
        }

        final Map<String, Object?> operationDict = _readMap(opEntry.value);
        final List<Object?> operationParameters = _readList(
          operationDict['parameters'],
        );
        final Set<(String, String)> opParamKeys = <(String, String)>{
          for (final Object? param in operationParameters)
            if (param is Map)
              (
                _readString(param['name']) ?? '',
                _readString(param['in']) ?? '',
              ),
        };
        final Map<String, Object?> normalizedOperation =
            Map<String, Object?>.from(operationDict)
              ..['parameters'] = <Object?>[
                ...operationParameters,
                for (final Object? param in pathParameters)
                  if (param is! Map ||
                      !opParamKeys.contains((
                        _readString(param['name']) ?? '',
                        _readString(param['in']) ?? '',
                      )))
                    param,
              ];

        if (_readString(normalizedOperation['operationId']) == null) {
          normalizedOperation['operationId'] = toSnakeCase(
            '${pathEntry.key}_$method',
          );
        }

        final String baseUrl = _resolveServerUrl(
          operationDict['servers'],
          pathBaseUrl,
        );

        final OperationEndpoint endpoint = OperationEndpoint(
          baseUrl: baseUrl,
          path: pathEntry.key,
          method: method,
        );

        final OperationParser parser = OperationParser(
          normalizedOperation,
          preservePropertyNames: preservePropertyNames,
        );

        final String localSchemeName = parser.getAuthSchemeName();
        final String? authSchemeName = localSchemeName.isNotEmpty
            ? localSchemeName
            : globalSchemeName;

        final Object? rawAuthScheme = authSchemeName == null
            ? null
            : authSchemes[authSchemeName];
        final Object? authScheme = rawAuthScheme is Map<String, Object?>
            ? dictToAuthScheme(rawAuthScheme)
            : (rawAuthScheme is Map
                  ? dictToAuthScheme(
                      rawAuthScheme.map(
                        (Object? key, Object? value) => MapEntry('$key', value),
                      ),
                    )
                  : rawAuthScheme);

        operations.add(
          ParsedOperation(
            name: parser.getFunctionName(),
            description:
                _readString(normalizedOperation['description']) ??
                _readString(normalizedOperation['summary']) ??
                '',
            endpoint: endpoint,
            operation: normalizedOperation,
            parameters: parser.getParameters(),
            returnValue:
                parser.getReturnValue() ??
                ApiParameter(
                  originalName: '',
                  paramLocation: '',
                  paramSchema: <String, Object?>{},
                ),
            authScheme: authScheme,
            authCredential: null,
            additionalContext: null,
          ),
        );
      }
    }

    return operations;
  }

  /// Normalizes invalid JSON schema types in [openapiSpec].
  Map<String, Object?> sanitizeSchemaTypes(Map<String, Object?> openapiSpec) {
    final Map<String, Object?> copy = _deepCopyMap(openapiSpec);

    void sanitizeTypeField(Map<String, Object?> schemaDict) {
      if (!schemaDict.containsKey('type')) {
        return;
      }
      final Object? typeValue = schemaDict['type'];
      if (typeValue is String) {
        final String normalizedType = typeValue.toLowerCase();
        if (_validSchemaTypes.contains(normalizedType)) {
          schemaDict['type'] = normalizedType;
        } else {
          schemaDict.remove('type');
        }
        return;
      }
      if (typeValue is List) {
        final List<String> validTypes = <String>[];
        for (final Object? entry in typeValue) {
          if (entry is String) {
            final String normalizedEntry = entry.toLowerCase();
            if (_validSchemaTypes.contains(normalizedEntry) &&
                !validTypes.contains(normalizedEntry)) {
              validTypes.add(normalizedEntry);
            }
          }
        }
        if (validTypes.isNotEmpty) {
          schemaDict['type'] = validTypes;
        } else {
          schemaDict.remove('type');
        }
      }
    }

    Object? sanitizeRecursive(
      Object? obj, {
      required _SchemaPosition position,
    }) {
      // Keywords such as default, enum, and examples hold instance data.
      if (position == _SchemaPosition.value) {
        return obj;
      }
      if (obj is Map) {
        final Map<String, Object?> map = _readMap(obj);
        if (position == _SchemaPosition.schema) {
          sanitizeTypeField(map);
        }
        for (final MapEntry<String, Object?> entry in map.entries.toList()) {
          final String key = entry.key;
          _SchemaPosition childPosition = position == _SchemaPosition.schema
              ? _SchemaPosition.value
              : _SchemaPosition.other;
          if (position == _SchemaPosition.schemaMap) {
            childPosition = _SchemaPosition.schema;
          } else if (position == _SchemaPosition.schema) {
            if (_nestedSchemaKeys.contains(key)) {
              childPosition = _SchemaPosition.schema;
            } else if (_schemaMapKeys.contains(key)) {
              childPosition = _SchemaPosition.schemaMap;
            } else if (_schemaListKeys.contains(key)) {
              childPosition = _SchemaPosition.schemaList;
            }
          } else if (position == _SchemaPosition.nameMap) {
            // Keys here are user-chosen names, such as a header named "x-next".
            childPosition = _SchemaPosition.other;
          } else if (_schemaContainerKeys.contains(key)) {
            childPosition = key == 'schema'
                ? _SchemaPosition.schema
                : _SchemaPosition.schemaMap;
          } else if (_instanceValueKeys.contains(key) || key.startsWith('x-')) {
            childPosition = _SchemaPosition.value;
          } else if (_namedMapKeys.contains(key)) {
            childPosition = _SchemaPosition.nameMap;
          }
          map[key] = sanitizeRecursive(entry.value, position: childPosition);
        }
        return map;
      } else if (obj is List) {
        final _SchemaPosition listPosition =
            position == _SchemaPosition.schemaList
            ? _SchemaPosition.schema
            : _SchemaPosition.other;
        return obj
            .map(
              (Object? item) =>
                  sanitizeRecursive(item, position: listPosition),
            )
            .toList();
      }
      return obj;
    }

    return sanitizeRecursive(copy, position: _SchemaPosition.other)
        as Map<String, Object?>;
  }

  Map<String, Object?> _resolveReferences(Map<String, Object?> openapiSpec) {
    final Map<String, Object?> copy = _deepCopyMap(openapiSpec);
    final Map<String, Object?> resolvedCache = <String, Object?>{};

    Object? resolvePointer(String pointer, Map<String, Object?> targetDoc) {
      final List<String> parts = pointer.split('/');
      Object? current = targetDoc;
      for (int i = 1; i < parts.length; i += 1) {
        if (current is! Map) {
          return null;
        }
        final Map<String, Object?> map = _readMap(current);
        final String decodedKey = parts[i]
            .replaceAll('~1', '/')
            .replaceAll('~0', '~');
        if (!map.containsKey(decodedKey)) {
          return null;
        }
        current = map[decodedKey];
      }
      return current;
    }

    (Object?, Map<String, Object?>) resolveRefWithDoc(
      String ref,
      Map<String, Object?> currentDoc,
    ) {
      if (ref.startsWith('#/') || ref == '#') {
        return (
          resolvePointer(ref == '#' ? '#/' : ref, currentDoc),
          currentDoc,
        );
      }

      // External ref format: "http(s)://...#/components/schemas/Pet" or "./models/pet.json#/Pet"
      final int hashIdx = ref.indexOf('#');
      final String docKey = hashIdx >= 0 ? ref.substring(0, hashIdx) : ref;
      final String fragment = hashIdx >= 0 ? ref.substring(hashIdx) : '#';

      Map<String, Object?>? extDoc =
          externalDocuments[docKey] ??
          externalDocuments[docKey.replaceFirst(RegExp(r'^\./'), '')];

      if (extDoc == null) {
        // Fallback: match by filename
        final String filename = docKey.split('/').last;
        for (final MapEntry<String, Map<String, Object?>> entry
            in externalDocuments.entries) {
          if (entry.key.endsWith(filename)) {
            extDoc = entry.value;
            break;
          }
        }
      }

      if (extDoc == null) {
        throw ArgumentError('External references not supported: $ref');
      }

      if (fragment == '#' || fragment.isEmpty) {
        return (extDoc, extDoc);
      }

      return (resolvePointer(fragment, extDoc), extDoc);
    }

    Object? recursiveResolve(
      Object? value,
      Map<String, Object?> activeDoc,
      Set<String> seenRefs,
    ) {
      if (value is Map) {
        final Map<String, Object?> map = _readMap(value);
        final String? ref = _readString(map[r'$ref']);
        if (ref != null) {
          if (seenRefs.contains(ref) && !resolvedCache.containsKey(ref)) {
            final Map<String, Object?> clone = Map<String, Object?>.from(map)
              ..remove(r'$ref');
            return clone;
          }

          seenRefs.add(ref);
          if (resolvedCache.containsKey(ref)) {
            return _deepCopyObject(resolvedCache[ref]);
          }

          final (Object? resolvedValue, Map<String, Object?> sourceDoc) =
              resolveRefWithDoc(ref, activeDoc);
          if (resolvedValue == null) {
            return map;
          }

          final Object? nested = recursiveResolve(
            resolvedValue,
            sourceDoc,
            seenRefs,
          );
          resolvedCache[ref] = _deepCopyObject(nested);
          return _deepCopyObject(nested);
        }

        final Map<String, Object?> output = <String, Object?>{};
        for (final MapEntry<String, Object?> entry in map.entries) {
          output[entry.key] = recursiveResolve(
            entry.value,
            activeDoc,
            seenRefs,
          );
        }
        return output;
      }

      if (value is List) {
        return value
            .map((Object? item) => recursiveResolve(item, activeDoc, seenRefs))
            .toList(growable: false);
      }
      return value;
    }

    return _readMap(recursiveResolve(copy, copy, <String>{}));
  }
}

Map<String, Object?> _deepCopyMap(Map<String, Object?> input) {
  return _readMap(_deepCopyObject(input));
}

Object? _deepCopyObject(Object? value) {
  if (value is Map) {
    final Map<String, Object?> source = _readMap(value);
    return source.map(
      (String key, Object? item) => MapEntry(key, _deepCopyObject(item)),
    );
  }
  if (value is List) {
    return value.map(_deepCopyObject).toList(growable: false);
  }
  return value;
}

Object? _authSchemeToJson(Object? authScheme) {
  if (authScheme == null) {
    return null;
  }
  if (authScheme is SecurityScheme) {
    return authScheme.toJson();
  }
  if (authScheme is Map) {
    return _readMap(authScheme);
  }
  return authScheme;
}

ApiParameter _apiParameterFromObject(Object? value) {
  if (value is ApiParameter) {
    return value.copyWith();
  }
  return ApiParameter.fromJson(value);
}

AuthCredential? _readAuthCredential(Object? value) {
  if (value is AuthCredential) {
    return value.copyWith();
  }
  return null;
}

Map<String, Object?> _readMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, Object?>{};
}

List<Object?> _readList(Object? value) {
  if (value is List<Object?>) {
    return List<Object?>.from(value);
  }
  if (value is List) {
    return value.cast<Object?>();
  }
  return <Object?>[];
}

String? _readString(Object? value) {
  if (value == null) {
    return null;
  }
  final String text = '$value';
  return text.isEmpty ? null : text;
}

/// Parses a JSON [source] string into a [ParsedOperation].
ParsedOperation parsedOperationFromJsonString(String source) {
  final Object? data = jsonDecode(source);
  return ParsedOperation.fromJson(data);
}
