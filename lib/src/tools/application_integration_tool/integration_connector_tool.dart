/// Tool wrapper for invoking Application Integration connector operations.
library;

import '../../auth/auth_credential.dart';
import '../../auth/exchanger/base_credential_exchanger.dart';
import '../../features/_feature_registry.dart';
import '../../models/llm_request.dart';
import '../_gemini_schema_util.dart';
import '../base_tool.dart';
import '../openapi_tool/auth/auth_helpers.dart';
import '../openapi_tool/openapi_spec_parser/rest_api_tool.dart';
import '../openapi_tool/openapi_spec_parser/tool_auth_handler.dart';
import '../tool_context.dart';

/// Tool that invokes an Application Integration connector operation.
class IntegrationConnectorTool extends BaseTool {
  /// Creates a connector tool wrapper around [restApiTool].
  IntegrationConnectorTool({
    required super.name,
    required super.description,
    required this.connectionName,
    required this.connectionHost,
    required this.connectionServiceName,
    this.entity,
    this.operation,
    this.action,
    required RestApiTool restApiTool,
    Object? authScheme,
    Object? authCredential,
    this.credentialKey,
  }) : _restApiTool = restApiTool,
       authScheme = authScheme is String
           ? jsonToAuthScheme(authScheme)
           : authScheme,
       authCredential = authCredential is String
           ? jsonToAuthCredential(authCredential)
           : authCredential as AuthCredential?;

  /// Declaration fields removed from model-facing schema.
  static const List<String> excludeFields = <String>[
    'connection_name',
    'service_name',
    'host',
    'entity',
    'operation',
    'action',
    'dynamic_auth_config',
  ];

  /// Declaration fields treated as optional regardless of source schema.
  static const List<String> optionalFields = <String>[
    'page_size',
    'page_token',
    'filter',
    'sortByColumns',
    'sort_by_columns',
  ];

  /// Connection resource name.
  final String connectionName;

  /// Connector host value.
  final String connectionHost;

  /// Service directory name for the connection.
  final String connectionServiceName;

  /// Optional entity name for entity operations.
  final String? entity;

  /// Optional operation name for entity operations.
  final String? operation;

  /// Optional action name for action operations.
  final String? action;

  final RestApiTool _restApiTool;

  /// Underlying [RestApiTool] invoked by this connector tool.
  RestApiTool get restApiTool => _restApiTool;

  @override
  set name(String value) {
    super.name = value;
    _restApiTool.name = value;
  }

  /// Optional auth scheme override for this connector tool.
  final Object? authScheme;

  /// Optional auth credential override for this connector tool.
  final AuthCredential? authCredential;

  /// Optional credential key for storing/loading exchanged credentials.
  final String? credentialKey;

  static const List<String> _dynamicAuthExcludeFields = <String>[
    'dynamic_auth_config',
    'dynamicAuthConfig',
  ];

  @override
  FunctionDeclaration? getDeclaration() {
    final FunctionDeclaration? baseDeclaration = _restApiTool.getDeclaration();
    final Map<String, Object?> schema = _readMap(baseDeclaration?.parameters);

    final Map<String, Object?> properties = _readMap(schema['properties']);
    final List<Object?> required = _readList(schema['required']);

    for (final String field in <String>[
      ...excludeFields,
      ..._dynamicAuthExcludeFields,
    ]) {
      properties.remove(field);
    }

    final Set<String> removable = <String>{
      ...optionalFields,
      ...excludeFields,
      ..._dynamicAuthExcludeFields,
    };
    required.removeWhere((Object? item) => removable.contains('$item'));

    schema['properties'] = properties;
    schema['required'] = required;

    if (isFeatureEnabled(FeatureName.jsonSchemaForFuncDecl)) {
      return FunctionDeclaration(
        name: name,
        description: description,
        parameters: schema,
      );
    }

    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: toGeminiSchema(schema.cast<String, dynamic>()),
    );
  }

  String? _prepareDynamicEuc(AuthCredential authCredential) {
    return authCredential.oauth2?.accessToken ??
        authCredential.http?.credentials.token;
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Map<String, dynamic> callArgs = Map<String, dynamic>.of(args);
    final ToolAuthHandler toolAuthHandler = ToolAuthHandler.fromToolContext(
      toolContext,
      authScheme,
      authCredential,
      credentialKey: credentialKey,
    );
    final AuthPreparationResult authResult;
    try {
      authResult = await toolAuthHandler.prepareAuthCredentials();
    } on CredentialExchangeError catch (error) {
      return <String, Object?>{
        'error': 'Tool $name execution failed: $error',
      };
    }

    if (authResult.state == 'pending') {
      return <String, Object?>{
        'pending': true,
        'message': 'Needs your authorization to access your data.',
      };
    }

    if (authResult.authCredential != null) {
      final String? authCredentialToken = _prepareDynamicEuc(
        authResult.authCredential!,
      );
      final Map<String, Object?> dynamicAuthPayload = <String, Object?>{
        'oauth2_auth_code_flow.access_token':
            authCredentialToken ?? <String, Object?>{},
      };
      callArgs['dynamic_auth_config'] = dynamicAuthPayload;
      callArgs['dynamicAuthConfig'] = dynamicAuthPayload;
    }

    callArgs['connection_name'] = connectionName;
    callArgs['service_name'] = connectionServiceName;
    callArgs['host'] = connectionHost;
    callArgs['entity'] = entity;
    callArgs['operation'] = operation;
    callArgs['action'] = action;

    return _restApiTool.call(args: callArgs, toolContext: toolContext);
  }

  @override
  String toString() {
    return 'IntegrationConnectorTool(name="$name", '
        'description="$description", connection_name="$connectionName", '
        'entity="$entity", operation="$operation", action="$action")';
  }
}

Map<String, Object?> _readMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map<String, dynamic>) {
    return value.map((String key, dynamic item) => MapEntry(key, item));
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
