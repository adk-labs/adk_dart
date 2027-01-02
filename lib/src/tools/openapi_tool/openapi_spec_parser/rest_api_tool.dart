/// REST API tool wrapper built from parsed OpenAPI operations.
library;

import 'dart:convert';
import 'dart:io';

import '../../../agents/readonly_context.dart';
import '../../../auth/auth_credential.dart';
import '../../../auth/exchanger/base_credential_exchanger.dart';
import '../../../errors/input_validation_error.dart';
import '../../../features/_feature_registry.dart';
import '../../../models/llm_request.dart';
import '../../../utils/mtls_utils.dart';
import '../../../version.dart';
import '../../_gemini_schema_util.dart';
import '../../base_tool.dart';
import '../../tool_context.dart';
import '../auth/auth_helpers.dart';
import '../auth/credential_exchangers/auto_auth_credential_exchanger.dart';
import '../common/common.dart';
import 'openapi_spec_parser.dart';
import 'operation_parser.dart';
import 'tool_auth_handler.dart';

/// State string returned by auth preparation.
typedef AuthPreparationState = String;

/// Callback that provides headers from a [ReadonlyContext].
typedef HeaderProvider = Map<String, String> Function(ReadonlyContext context);

/// Callback that executes an HTTP request with normalized request parameters.
typedef RestApiRequestExecutor =
    Future<RestApiResponse> Function({
      required Map<String, Object?> requestParams,
    });

/// Converts `snake_case` text to `lowerCamelCase`.
String snakeToLowerCamel(String snakeCaseString) {
  if (!snakeCaseString.contains('_')) {
    return snakeCaseString;
  }

  final List<String> parts = snakeCaseString.split('_');
  return parts.asMap().entries.map((MapEntry<int, String> entry) {
    if (entry.key == 0) {
      return entry.value.toLowerCase();
    }
    if (entry.value.isEmpty) {
      return '';
    }
    return '${entry.value[0].toUpperCase()}${entry.value.substring(1).toLowerCase()}';
  }).join();
}

/// Container for normalized REST API responses.
class RestApiResponse {
  /// Creates an HTTP response wrapper for REST tool calls.
  RestApiResponse({
    required this.statusCode,
    this.text = '',
    this.jsonData,
    Map<String, List<String>>? headers,
  }) : headers = headers ?? <String, List<String>>{};

  /// The HTTP status code.
  final int statusCode;

  /// The raw response body text.
  final String text;

  /// Parsed JSON response payload, when available.
  final Object? jsonData;

  /// The response headers.
  final Map<String, List<String>> headers;

  /// Whether the status code is a 2xx success code.
  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}

/// A tool that executes one OpenAPI operation as an HTTP request.
class RestApiTool extends BaseTool {
  /// Creates a REST API tool for a parsed OpenAPI [operation].
  RestApiTool({
    required String name,
    required super.description,
    required this.endpoint,
    required Object operation,
    Object? authScheme,
    Object? authCredential,
    bool shouldParseOperation = true,
    this._sslVerify,
    this._headerProvider,
    this._credentialKey,
    RestApiRequestExecutor? requestExecutor,
    this.allowPrivateNetworkAccess = false,
  }) : operation = _readMap(operation),
       _requestExecutor = requestExecutor ?? _request,
       credentialExchanger = AutoAuthCredentialExchanger(),
       super(name: name.length > 60 ? name.substring(0, 60) : name) {
    configureAuthCredential(authCredential);
    configureAuthScheme(authScheme);
    if (shouldParseOperation) {
      _operationParser = OperationParser(this.operation);
    }
  }

  /// The target endpoint for this tool.
  final OperationEndpoint endpoint;

  /// The normalized OpenAPI operation object.
  final Map<String, Object?> operation;
  final RestApiRequestExecutor _requestExecutor;

  /// The credential exchanger used by interactive auth flows.
  final AutoAuthCredentialExchanger credentialExchanger;

  late OperationParser _operationParser;

  /// The configured auth scheme for request preparation.
  Object? authScheme;

  /// The configured auth credential for request preparation.
  AuthCredential? authCredential;

  /// Whether requests to loopback, private, link-local, or internal hosts are allowed.
  final bool allowPrivateNetworkAccess;

  final Map<String, String> _defaultHeaders = <String, String>{};
  Object? _sslVerify;
  final HeaderProvider? _headerProvider;
  String? _credentialKey;

  /// Creates a [RestApiTool] from a typed [ParsedOperation].
  static RestApiTool fromParsedOperation(
    ParsedOperation parsed, {
    Object? sslVerify,
    HeaderProvider? headerProvider,
    RestApiRequestExecutor? requestExecutor,
    bool allowPrivateNetworkAccess = false,
  }) {
    final OperationParser operationParser = OperationParser.load(
      parsed.operation,
      parsed.parameters,
      parsed.returnValue,
    );

    final String toolName = toSnakeCase(operationParser.getFunctionName());
    final RestApiTool generated = RestApiTool(
      name: toolName,
      description:
          _readString(parsed.operation['description']) ??
          _readString(parsed.operation['summary']) ??
          '',
      endpoint: parsed.endpoint,
      operation: parsed.operation,
      authScheme: parsed.authScheme,
      authCredential: parsed.authCredential,
      sslVerify: sslVerify,
      headerProvider: headerProvider,
      requestExecutor: requestExecutor,
      allowPrivateNetworkAccess: allowPrivateNetworkAccess,
    );
    generated._operationParser = operationParser;
    return generated;
  }

  /// Creates a [RestApiTool] from a serialized [ParsedOperation] string.
  static RestApiTool fromParsedOperationStr(String parsedOperationStr) {
    final ParsedOperation operation = parsedOperationFromJsonString(
      parsedOperationStr,
    );
    return RestApiTool.fromParsedOperation(operation);
  }

  /// Returns the function declaration schema for this REST operation.
  @override
  FunctionDeclaration? getDeclaration() {
    final Map<String, Object?> schema = _operationParser.getJsonSchema();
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
      parameters: toGeminiSchema(schema),
    );
  }

  /// Configures the auth scheme used for this operation.
  void configureAuthScheme(Object? authScheme) {
    if (authScheme is String) {
      this.authScheme = jsonToAuthScheme(authScheme);
      return;
    }
    if (authScheme is Map<String, Object?>) {
      this.authScheme = dictToAuthScheme(authScheme);
      return;
    }
    if (authScheme is Map) {
      this.authScheme = dictToAuthScheme(
        authScheme.map((Object? key, Object? value) => MapEntry('$key', value)),
      );
      return;
    }
    this.authScheme = authScheme;
  }

  /// Configures the auth credential used for this operation.
  void configureAuthCredential(Object? authCredential) {
    if (authCredential is AuthCredential) {
      this.authCredential = authCredential.copyWith();
      return;
    }
    if (authCredential is String && authCredential.isNotEmpty) {
      this.authCredential = _credentialFromJsonString(authCredential);
      return;
    }
    if (authCredential is Map) {
      this.authCredential = _credentialFromMap(
        authCredential.map(
          (Object? key, Object? value) => MapEntry('$key', value),
        ),
      );
      return;
    }
    this.authCredential = null;
  }

  /// Overrides the key used to store and load exchanged credentials.
  void configureCredentialKey(String? credentialKey) {
    _credentialKey = credentialKey;
  }

  /// Configures TLS certificate verification behavior.
  void configureSslVerify([Object? sslVerify]) {
    _sslVerify = sslVerify;
  }

  /// Sets default headers appended to every outgoing request.
  void setDefaultHeaders(Map<String, String> headers) {
    _defaultHeaders
      ..clear()
      ..addAll(headers);
  }

  AuthParameterBinding _prepareAuthRequestParams(
    Object authScheme,
    AuthCredential authCredential,
  ) {
    return credentialToParam(authScheme, authCredential);
  }

  /// Prepares request parameters from operation [parameters] and [kwargs].
  Map<String, Object?> prepareRequestParams(
    List<ApiParameter> parameters,
    Map<String, Object?> kwargs,
  ) {
    return _prepareRequestParams(parameters, kwargs);
  }

  Map<String, Object?> _prepareRequestParams(
    List<ApiParameter> parameters,
    Map<String, Object?> kwargs,
  ) {
    final String method = endpoint.method.toLowerCase();
    if (method.isEmpty) {
      throw ArgumentError('Operation method not found.');
    }

    final Map<String, Object?> pathParams = <String, Object?>{};
    final Map<String, Object?> queryParams = <String, Object?>{};
    final Map<String, Object?> headerParams = <String, Object?>{};
    final Map<String, Object?> cookieParams = <String, Object?>{};
    final Set<String> spreadQueryKeys = <String>{};

    headerParams['User-Agent'] = 'google-adk/$adkVersion (tool: $name)';

    final Map<String, String> additionalHeaders =
        authCredential?.http?.additionalHeaders ?? <String, String>{};
    headerParams.addAll(additionalHeaders);

    final Map<String, ApiParameter> paramsMap = <String, ApiParameter>{
      for (final ApiParameter parameter in parameters)
        parameter.pyName: parameter,
    };

    for (final MapEntry<String, Object?> entry in kwargs.entries) {
      final ApiParameter? parameter = paramsMap[entry.key];
      if (parameter == null) {
        continue;
      }

      final String originalName = parameter.originalName;
      switch (parameter.paramLocation) {
        case 'path':
          if (entry.value != null) {
            final String rawValue = _toParamString(entry.value);
            if (rawValue.trim().isEmpty) {
              break;
            }
            if (rawValue == '.' || rawValue == '..') {
              throw InputValidationError(
                "Invalid path parameter '${parameter.pyName}': "
                "dot-segments '.' and '..' are not allowed.",
              );
            }
            pathParams[originalName] = Uri.encodeComponent(rawValue);
          }
          break;
        case 'query':
          if (entry.value != null &&
              entry.value != '' &&
              !(entry.value is Iterable && (entry.value as Iterable).isEmpty) &&
              !(entry.value is Map && (entry.value as Map).isEmpty)) {
            for (final MapEntry<String, Object?> serialized
                in _serializeQueryParam(parameter, entry.value).entries) {
              if (serialized.key != originalName) {
                if (queryParams.containsKey(serialized.key) &&
                    !spreadQueryKeys.contains(serialized.key)) {
                  continue;
                }
                spreadQueryKeys.add(serialized.key);
              } else {
                spreadQueryKeys.remove(serialized.key);
              }
              queryParams[serialized.key] = serialized.value;
            }
          }
          break;
        case 'header':
          if (entry.value != null) {
            headerParams[originalName] = _toParamString(entry.value);
          }
          break;
        case 'cookie':
          if (entry.value != null) {
            cookieParams[originalName] = _toParamString(entry.value);
          }
          break;
      }
    }

    final String normalizedBaseUrl = endpoint.baseUrl.endsWith('/')
        ? endpoint.baseUrl.substring(0, endpoint.baseUrl.length - 1)
        : endpoint.baseUrl;
    String url =
        '$normalizedBaseUrl${_formatPath(endpoint.path, pathParams, parameters)}';

    // Preserve query params that may be embedded in the OpenAPI path itself.
    final Uri parsedUrl = Uri.parse(url);
    if (parsedUrl.hasQuery || parsedUrl.fragment.isNotEmpty) {
      parsedUrl.queryParametersAll.forEach((String key, List<String> values) {
        if (!queryParams.containsKey(key) || spreadQueryKeys.contains(key)) {
          spreadQueryKeys.remove(key);
          queryParams[key] = values.length == 1 ? values.first : values;
        }
      });
      final int queryStart = url.indexOf('?');
      final int fragmentStart = url.indexOf('#');
      int trimIndex = -1;
      if (queryStart >= 0 && fragmentStart >= 0) {
        trimIndex = queryStart < fragmentStart ? queryStart : fragmentStart;
      } else if (queryStart >= 0) {
        trimIndex = queryStart;
      } else if (fragmentStart >= 0) {
        trimIndex = fragmentStart;
      }
      if (trimIndex >= 0) {
        url = url.substring(0, trimIndex);
      }
    }

    final Map<String, Object?> bodyKwargs = <String, Object?>{};
    final Map<String, Object?> requestBody = _readMap(operation['requestBody']);
    if (requestBody.containsKey(r'$ref')) {
      throw ArgumentError('Request body is an unresolved \$ref.');
    }
    final Map<String, Object?> content = _readMap(requestBody['content']);
    if (content.isNotEmpty) {
      final String mimeType = content.keys.first;
      final Map<String, Object?> mediaTypeObject = _readMap(content[mimeType]);
      final Object? rawMediaSchema = mediaTypeObject['schema'];
      if (rawMediaSchema is Map && rawMediaSchema.containsKey(r'$ref')) {
        throw ArgumentError(
          "Request body media type '$mimeType' schema is an unresolved \$ref.",
        );
      }
      final Map<String, Object?> schema = _readMap(rawMediaSchema);

      Object? bodyData;
      final String schemaType = (_readString(schema['type']) ?? '')
          .toLowerCase();
      if (schemaType == 'object') {
        final Map<String, Object?> objectBody = <String, Object?>{};
        for (final ApiParameter parameter in parameters) {
          if (parameter.paramLocation == 'body' &&
              kwargs.containsKey(parameter.pyName)) {
            objectBody[parameter.originalName] = kwargs[parameter.pyName];
          }
        }
        bodyData = objectBody;
      } else if (schemaType == 'array') {
        for (final ApiParameter parameter in parameters) {
          if (parameter.paramLocation == 'body' &&
              parameter.pyName == 'array') {
            bodyData = kwargs['array'];
            break;
          }
        }
      } else {
        for (final ApiParameter parameter in parameters) {
          if (parameter.paramLocation == 'body') {
            bodyData = kwargs.containsKey(parameter.pyName)
                ? kwargs[parameter.pyName]
                : null;
            break;
          }
        }
      }

      final String baseMimeType = mimeType.split(';').first.trim().toLowerCase();
      if ((baseMimeType == 'application/json' ||
              baseMimeType.endsWith('+json')) &&
          bodyData != null) {
        bodyKwargs['json'] = bodyData;
      } else if (baseMimeType == 'application/x-www-form-urlencoded') {
        bodyKwargs['data'] = bodyData;
      } else if (baseMimeType == 'multipart/form-data') {
        bodyKwargs['files'] = bodyData;
      } else if (baseMimeType == 'application/octet-stream' ||
          baseMimeType == 'text/plain') {
        if (bodyData is String) {
          final String? charset = _extractCharsetFromMimeType(mimeType);
          if (charset == null || charset.isEmpty) {
            bodyKwargs['content'] = bodyData;
          } else {
            final Encoding? encoding = _resolveCharsetEncoding(charset);
            if (encoding == null) {
              throw InputValidationError(
                "Request body cannot be encoded as '$charset'.",
              );
            }
            try {
              bodyKwargs['content'] = encoding.encode(bodyData);
            } catch (_) {
              throw InputValidationError(
                "Request body cannot be encoded as '$charset'.",
              );
            }
          }
        } else if (bodyData is List<int>) {
          bodyKwargs['content'] = bodyData;
        } else {
          bodyKwargs['data'] = bodyData;
        }
      }

      if (baseMimeType.isNotEmpty && baseMimeType != 'multipart/form-data') {
        headerParams['Content-Type'] = mimeType;
      }
    }

    final Map<String, Object?> filteredQueryParams = <String, Object?>{
      for (final MapEntry<String, Object?> entry in queryParams.entries)
        if (entry.value != null) entry.key: entry.value,
    };

    for (final MapEntry<String, String> entry in _defaultHeaders.entries) {
      headerParams.putIfAbsent(entry.key, () => entry.value);
    }

    return <String, Object?>{
      'method': method,
      'url': url,
      'params': filteredQueryParams,
      'headers': headerParams,
      'cookies': cookieParams,
      ...bodyKwargs,
    };
  }

  /// Runs the tool with [args] in the provided [toolContext].
  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) {
    return call(args: args, toolContext: toolContext);
  }

  /// Executes the REST operation and returns a structured response payload.
  Future<Map<String, Object?>> call({
    required Map<String, dynamic> args,
    ToolContext? toolContext,
    bool retriedAfter401 = false,
  }) async {
    final ToolAuthHandler authHandler = ToolAuthHandler.fromToolContext(
      toolContext,
      authScheme,
      authCredential,
      credentialExchanger: credentialExchanger,
      credentialKey: _credentialKey,
    );

    final AuthPreparationResult authResult;
    try {
      authResult = await authHandler.prepareAuthCredentials();
    } on CredentialExchangeError catch (error) {
      return <String, Object?>{
        'error':
            'Tool $name execution failed. Analyze this execution error and your '
            "inputs. Retry with adjustments if applicable. But make sure don't "
            'retry more than 3 times. Execution Error: $error',
      };
    }
    final String authState = authResult.state;
    final Object? effectiveAuthScheme = authResult.authScheme;
    final AuthCredential? effectiveAuthCredential = authResult.authCredential;

    if (authState == 'pending') {
      return <String, Object?>{
        'pending': true,
        'message': 'Needs your authorization to access your data.',
      };
    }

    List<ApiParameter> apiParams = _operationParser.getParameters();
    final Map<String, Object?> apiArgs = <String, Object?>{
      for (final MapEntry<String, dynamic> entry in args.entries)
        entry.key: entry.value,
    };

    for (final ApiParameter parameter in apiParams) {
      if (apiArgs.containsKey(parameter.pyName)) {
        continue;
      }
      final Object? defaultValue = parameter.paramSchema['default'];
      if (parameter.required && defaultValue != null) {
        apiArgs[parameter.pyName] = defaultValue;
      }
    }

    if (effectiveAuthScheme != null && effectiveAuthCredential != null) {
      final AuthParameterBinding authBinding = _prepareAuthRequestParams(
        effectiveAuthScheme,
        effectiveAuthCredential,
      );
      if (authBinding.parameter != null && authBinding.args != null) {
        apiParams = <ApiParameter>[authBinding.parameter!, ...apiParams];
        apiArgs.addAll(authBinding.args!);
      }
    }

    RestApiResponse response;
    try {
      final Map<String, Object?> requestParams = _prepareRequestParams(
        apiParams,
        apiArgs,
      );
      if (_sslVerify != null) {
        requestParams['verify'] = _sslVerify;
      }

      if (_headerProvider != null && toolContext != null) {
        final Map<String, String> providerHeaders = _headerProvider(
          toolContext,
        );
        if (providerHeaders.isNotEmpty) {
          final Map<String, Object?> headers = _readMap(
            requestParams['headers'],
          );
          headers.addAll(providerHeaders);
          requestParams['headers'] = headers;
        }
      }

      if (!allowPrivateNetworkAccess) {
        _validateRequestUrl(_readString(requestParams['url']) ?? '');
      }
      requestParams['allowPrivateNetworkAccess'] = allowPrivateNetworkAccess;

      response = await _requestExecutor(requestParams: requestParams);
    } catch (error) {
      return <String, Object?>{
        'error':
            'Tool $name execution failed. Analyze this execution error and your inputs. '
            'Retry with adjustments if applicable. But make sure don\'t retry more than 3 times. '
            'Execution Error: $error',
      };
    }

    if (response.isSuccess) {
      final Object? jsonData = response.jsonData;
      if (jsonData is Map<String, Object?>) {
        return jsonData;
      }
      if (jsonData is List) {
        return <String, Object?>{'data': jsonData};
      }

      if (response.text.isNotEmpty) {
        try {
          final Object? decoded = jsonDecode(response.text);
          if (decoded is Map) {
            return decoded.map(
              (Object? key, Object? value) => MapEntry('$key', value),
            );
          }
          return <String, Object?>{'data': decoded};
        } catch (_) {
          if (response.text.trim().isNotEmpty) {
            return <String, Object?>{'text': response.text};
          }
          return <String, Object?>{
            'text': response.text,
            'message':
                'The response body was empty. Status Code: ${response.statusCode}',
          };
        }
      }
      return <String, Object?>{
        'text': response.text,
        'message':
            'The response body was empty. Status Code: ${response.statusCode}',
      };
    }

    if (response.statusCode == 401 &&
        !retriedAfter401 &&
        effectiveAuthCredential != null &&
        toolContext != null) {
      final bool isServiceAccount =
          authResult.sourceAuthType == AuthCredentialType.serviceAccount;
      String wwwAuth = '';
      for (final MapEntry<String, List<String>> entry
          in response.headers.entries) {
        if (entry.key.toLowerCase() == 'www-authenticate') {
          wwwAuth = entry.value.join(',').toLowerCase();
          break;
        }
      }
      final bool tokenRejected = isServiceAccount
          ? (wwwAuth.isEmpty ||
              wwwAuth.contains('invalid_token') ||
              (wwwAuth.contains('bearer') &&
                  !wwwAuth.contains('insufficient_scope') &&
                  !wwwAuth.contains('invalid_request')))
          : (wwwAuth.contains('invalid_token') || wwwAuth.isEmpty);
      if (tokenRejected) {
        final String recovery = await authHandler.handleUnauthorizedError(
          activeCredential: effectiveAuthCredential,
        );
        if ((recovery == 'refreshed' || recovery == 'reauth_requested') &&
            isGoogleApisUrl(endpoint.baseUrl)) {
          clearClientCertCache();
        }
        if (recovery == 'refreshed') {
          return call(
            args: args,
            toolContext: toolContext,
            retriedAfter401: true,
          );
        }
      }
    }

    final String errorDetails = response.text;
    return <String, Object?>{
      'error':
          'Tool $name execution failed. Analyze this execution error and your inputs. '
          'Retry with adjustments if applicable. But make sure don\'t retry more than 3 times. '
          'Execution Error: Status Code: ${response.statusCode}, $errorDetails',
    };
  }

  @override
  String toString() {
    return 'RestApiTool(name="$name", description="$description", endpoint="$endpoint")';
  }

  /// Returns a verbose string including operation and auth configuration.
  String toDetailedString() {
    return 'RestApiTool(name="$name", description="$description", endpoint="$endpoint", '
        'operation="$operation", authScheme="$authScheme", authCredential="$authCredential")';
  }
}

const Set<String> _blockedHostnames = <String>{
  'localhost',
  'metadata',
  'metadata.goog',
};

const List<String> _blockedHostnameSuffixes = <String>[
  '.localhost',
  '.local',
  '.internal',
  '.metadata.goog',
];

String _extractRawUrlAuthority(String url) {
  final int schemeSep = url.indexOf('://');
  if (schemeSep < 0) {
    return '';
  }
  final String rest = url.substring(schemeSep + 3);
  int end = rest.length;
  for (final String delimiter in const <String>['/', '?', '#']) {
    final int idx = rest.indexOf(delimiter);
    if (idx >= 0 && idx < end) {
      end = idx;
    }
  }
  return rest.substring(0, end);
}

/// Optional test hook overriding DNS resolution in SSRF validation.
Future<List<InternetAddress>> Function(String host)? restApiDnsLookupForTest;

/// Asynchronously validates [rawUrl] against SSRF rules including DNS
/// resolution checks for non-literal hostnames.
Future<void> _validateRequestUrlAsync(String rawUrl) async {
  _validateRequestUrl(rawUrl);
  final Uri uri = Uri.parse(rawUrl);
  String host = uri.host.trim();
  if (host.startsWith('[') && host.endsWith(']') && host.length > 2) {
    host = host.substring(1, host.length - 1);
  }
  if (InternetAddress.tryParse(host) != null) {
    return;
  }
  final Future<List<InternetAddress>> Function(String) lookup =
      restApiDnsLookupForTest ?? InternetAddress.lookup;
  final List<InternetAddress> addresses = await lookup(host);
  for (final InternetAddress address in addresses) {
    if (_isRestrictedAddress(address)) {
      throw ArgumentError('Blocked host: $host');
    }
  }
}

void _validateRequestUrl(String rawUrl) {
  final int schemeSep = rawUrl.indexOf('://');
  if (schemeSep <= 0) {
    throw ArgumentError('Unsupported url scheme: $rawUrl');
  }
  final String rawScheme = rawUrl.substring(0, schemeSep).toLowerCase();
  if (rawScheme != 'http' && rawScheme != 'https') {
    throw ArgumentError('Unsupported url scheme: $rawUrl');
  }
  final String rawAuthority = _extractRawUrlAuthority(rawUrl);
  if (rawAuthority.contains(r'\')) {
    throw ArgumentError('Backslash in url authority: $rawUrl');
  }
  final Uri? uri = Uri.tryParse(rawUrl);
  if (uri == null || !uri.hasScheme) {
    throw ArgumentError('Unsupported url scheme: $rawUrl');
  }
  final String scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    throw ArgumentError('Unsupported url scheme: $rawUrl');
  }
  if (uri.authority.contains(r'\') ||
      uri.userInfo.toLowerCase().contains('%5c')) {
    throw ArgumentError('Backslash in url authority: $rawUrl');
  }
  String host = uri.host.trim();
  if (host.startsWith('[') && host.endsWith(']') && host.length > 2) {
    host = host.substring(1, host.length - 1);
  }
  if (host.isEmpty) {
    throw ArgumentError('URL is missing a hostname: $rawUrl');
  }
  final String normalizedHost = host
      .replaceFirst(RegExp(r'\.+$'), '')
      .toLowerCase();
  if (_blockedHostnames.contains(normalizedHost) ||
      _blockedHostnameSuffixes.any(normalizedHost.endsWith)) {
    throw ArgumentError('Blocked host: $host');
  }
  final InternetAddress? parsedIp = InternetAddress.tryParse(host);
  if (parsedIp != null && _isRestrictedAddress(parsedIp)) {
    throw ArgumentError('Blocked host: $host');
  }
}

bool _isRestrictedAddress(InternetAddress address) {
  if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
    return true;
  }
  final List<int> bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && bytes.length == 4) {
    return _isRestrictedIpv4(bytes);
  }
  if (address.type == InternetAddressType.IPv6 && bytes.length == 16) {
    if (bytes.every((int byte) => byte == 0)) {
      return true;
    }
    if ((bytes[0] & 0xfe) == 0xfc) {
      return true;
    }
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) {
      return true;
    }
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0xc0) {
      return true;
    }
    if (bytes[0] == 0x20 &&
        bytes[1] == 0x01 &&
        bytes[2] == 0x0d &&
        bytes[3] == 0xb8) {
      return true;
    }
    final bool ipv4Mapped =
        bytes.take(10).every((int byte) => byte == 0) &&
        bytes[10] == 0xff &&
        bytes[11] == 0xff;
    if (ipv4Mapped) {
      return _isRestrictedIpv4(bytes.sublist(12));
    }
    final bool nat64 =
        bytes[0] == 0x00 &&
        bytes[1] == 0x64 &&
        bytes[2] == 0xff &&
        bytes[3] == 0x9b &&
        bytes.sublist(4, 12).every((int byte) => byte == 0);
    if (nat64) {
      return _isRestrictedIpv4(bytes.sublist(12));
    }
    if (bytes[0] == 0x20 && bytes[1] == 0x02) {
      return _isRestrictedIpv4(bytes.sublist(2, 6));
    }
    if (bytes.take(12).every((int byte) => byte == 0)) {
      return _isRestrictedIpv4(bytes.sublist(12));
    }
  }
  return false;
}

bool _isRestrictedIpv4(List<int> bytes) {
  final int first = bytes[0];
  final int second = bytes[1];
  if (first == 0 || first == 10 || first == 127 || first >= 224) {
    return true;
  }
  if (first == 100 && second >= 64 && second <= 127) {
    return true;
  }
  if (first == 169 && second == 254) {
    return true;
  }
  if (first == 172 && second >= 16 && second <= 31) {
    return true;
  }
  if (first == 192 && second == 168) {
    return true;
  }
  if (first == 192 && second == 0 && (bytes[2] == 0 || bytes[2] == 2)) {
    return true;
  }
  if (first == 192 && second == 88 && bytes[2] == 99) {
    return true;
  }
  if (first == 198 && (second == 18 || second == 19)) {
    return true;
  }
  if (first == 198 && second == 51 && bytes[2] == 100) {
    return true;
  }
  if (first == 203 && second == 0 && bytes[2] == 113) {
    return true;
  }
  return false;
}

Future<RestApiResponse> _request({
  required Map<String, Object?> requestParams,
}) async {
  final String method = (_readString(requestParams['method']) ?? '')
      .toUpperCase();
  final String rawUrl = _readString(requestParams['url']) ?? '';
  final Map<String, Object?> params = _readMap(requestParams['params']);
  final Map<String, Object?> headers = _readMap(requestParams['headers']);
  final Map<String, Object?> cookies = _readMap(requestParams['cookies']);

  Uri uri = Uri.parse(rawUrl);
  if (params.isNotEmpty) {
    final Map<String, Object> query = <String, Object>{};
    for (final MapEntry<String, Object?> entry in params.entries) {
      final Object? value = entry.value;
      if (value == null) {
        continue;
      }
      if (value is Iterable) {
        query[entry.key] = value
            .where((Object? item) => item != null)
            .map((Object? item) => '$item')
            .toList(growable: false);
      } else {
        query[entry.key] = '$value';
      }
    }
    uri = uri.replace(queryParameters: query.isEmpty ? null : query);
  }

  final Object? verify = requestParams['verify'];
  final bool allowPrivate = requestParams['allowPrivateNetworkAccess'] == true;
  final HttpClient client = _buildHttpClient(verify);
  try {
    Uri currentUri = uri;
    late HttpClientResponse response;
    for (int redirectCount = 0; redirectCount <= 5; redirectCount += 1) {
      if (!allowPrivate) {
        await _validateRequestUrlAsync(currentUri.toString());
      }
      final HttpClientRequest request = await client.openUrl(
        method,
        currentUri,
      );
      request.followRedirects = false;

      for (final MapEntry<String, Object?> entry in headers.entries) {
        if (entry.value == null) {
          continue;
        }
        request.headers.set(entry.key, '${entry.value}');
      }

      if (cookies.isNotEmpty) {
        final String cookieHeader = cookies.entries
            .where((MapEntry<String, Object?> entry) => entry.value != null)
            .map(
              (MapEntry<String, Object?> entry) =>
                  '${entry.key}=${entry.value}',
            )
            .join('; ');
        if (cookieHeader.isNotEmpty) {
          request.headers.set(HttpHeaders.cookieHeader, cookieHeader);
        }
      }

      if (redirectCount == 0) {
        if (requestParams.containsKey('json')) {
          request.headers.contentType ??= ContentType.json;
          request.write(jsonEncode(requestParams['json']));
        } else if (requestParams.containsKey('content')) {
          final Object? content = requestParams['content'];
          if (content is List<int>) {
            request.add(content);
          } else if (content != null) {
            request.write('$content');
          }
        } else if (requestParams.containsKey('data')) {
          final Object? data = requestParams['data'];
          if (data is Map) {
            request.write(
              data.entries
                  .map(
                    (MapEntry<Object?, Object?> entry) =>
                        '${Uri.encodeQueryComponent('${entry.key}')}=${Uri.encodeQueryComponent('${entry.value ?? ''}')}',
                  )
                  .join('&'),
            );
          } else if (data is List<int>) {
            request.add(data);
          } else if (data != null) {
            request.write('$data');
          }
        } else if (requestParams.containsKey('files')) {
          final Object? files = requestParams['files'];
          if (files is Map) {
            final String boundary =
                '----adkDartBoundary${DateTime.now().microsecondsSinceEpoch}';
            request.headers.contentType = ContentType(
              'multipart',
              'form-data',
              parameters: <String, String>{'boundary': boundary},
            );
            for (final MapEntry<Object?, Object?> entry in files.entries) {
              final String fieldName = '${entry.key}';
              final Object? fieldValue = entry.value;
              request.write('--$boundary\r\n');
              if (fieldValue is List<int>) {
                request.write(
                  'Content-Disposition: form-data; name="$fieldName"; filename="$fieldName"\r\n'
                  'Content-Type: application/octet-stream\r\n\r\n',
                );
                request.add(fieldValue);
                request.write('\r\n');
              } else {
                request.write(
                  'Content-Disposition: form-data; name="$fieldName"\r\n\r\n'
                  '${fieldValue ?? ''}\r\n',
                );
              }
            }
            request.write('--$boundary--\r\n');
          } else if (files is List<int>) {
            request.add(files);
          }
        }
      }

      response = await request.close();
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final String? location = response.headers.value(
          HttpHeaders.locationHeader,
        );
        await response.drain<void>();
        if (location == null || location.isEmpty || redirectCount >= 5) {
          break;
        }
        currentUri = currentUri.resolve(location);
        continue;
      }
      break;
    }
    final List<int> bytes = await response.fold<List<int>>(<int>[], (
      List<int> previous,
      List<int> element,
    ) {
      previous.addAll(element);
      return previous;
    });

    final String text = utf8.decode(bytes, allowMalformed: true);
    Object? parsed;
    if (text.isNotEmpty) {
      try {
        parsed = jsonDecode(text);
      } catch (_) {
        parsed = null;
      }
    }

    final Map<String, List<String>> responseHeaders = <String, List<String>>{};
    response.headers.forEach((String name, List<String> values) {
      responseHeaders[name] = List<String>.from(values);
    });

    return RestApiResponse(
      statusCode: response.statusCode,
      text: text,
      jsonData: parsed,
      headers: responseHeaders,
    );
  } finally {
    client.close(force: true);
  }
}

HttpClient _buildHttpClient(Object? verify) {
  if (verify is SecurityContext) {
    return HttpClient(context: verify);
  }

  if (verify is String && verify.isNotEmpty) {
    final SecurityContext context = SecurityContext(withTrustedRoots: true)
      ..setTrustedCertificates(verify);
    return HttpClient(context: context);
  }

  final HttpClient client = HttpClient();
  if (verify == false) {
    client.badCertificateCallback = (X509Certificate _, String _, int _) =>
        true;
  }
  return client;
}

String _formatPath(
  String path,
  Map<String, Object?> pathParams, [
  List<ApiParameter> parameters = const <ApiParameter>[],
]) {
  return path.replaceAllMapped(RegExp(r'\{([^}]+)\}'), (Match match) {
    final String key = match.group(1) ?? '';
    if (!pathParams.containsKey(key)) {
      String missingParam = key;
      for (final ApiParameter param in parameters) {
        if (param.paramLocation == 'path' &&
            param.originalName == key &&
            param.pyName.isNotEmpty) {
          missingParam = param.pyName;
          break;
        }
      }
      throw InputValidationError(
        "Missing required path parameter '$missingParam'.",
      );
    }
    return '${pathParams[key] ?? ''}';
  });
}

String _toParamString(Object? value) {
  if (value is bool) {
    return value ? 'true' : 'false';
  }
  if (value is Iterable) {
    return value
        .where((Object? item) => item != null)
        .map(_toParamString)
        .join(',');
  }
  if (value is Map) {
    final List<String> parts = <String>[];
    for (final MapEntry<Object?, Object?> entry in value.entries) {
      if (entry.value != null) {
        parts.add('${entry.key},${_toParamString(entry.value)}');
      }
    }
    return parts.join(',');
  }
  return '$value';
}

Map<String, Object?> _serializeQueryParam(ApiParameter param, Object? value) {
  final String name = param.originalName;
  final String style = param.style ?? 'form';
  final bool explode = param.explode ?? (style == 'form');

  if (value is Map) {
    if (style == 'deepObject') {
      return <String, Object?>{
        for (final MapEntry<Object?, Object?> entry in value.entries)
          if (entry.value != null)
            '$name[${entry.key}]': _toParamString(entry.value),
      };
    }
    if (style == 'form') {
      if (explode) {
        final Object? properties = param.paramSchema['properties'];
        final Object? additionalProps =
            param.paramSchema['additionalProperties'];
        final Set<String>? allowedKeys =
            properties is Map &&
                additionalProps != true &&
                additionalProps is! Map
            ? properties.keys.map((Object? k) => '$k').toSet()
            : null;
        return <String, Object?>{
          for (final MapEntry<Object?, Object?> entry in value.entries)
            if (entry.value != null &&
                (allowedKeys == null || allowedKeys.contains('${entry.key}')))
              '${entry.key}': _toParamString(entry.value),
        };
      }
      final String joined = <String>[
        for (final MapEntry<Object?, Object?> entry in value.entries)
          if (entry.value != null) ...<String>[
            '${entry.key}',
            _toParamString(entry.value),
          ],
      ].join(',');
      return joined.isNotEmpty
          ? <String, Object?>{name: joined}
          : <String, Object?>{};
    }
    return <String, Object?>{name: value};
  }

  if (value is Iterable && value is! String) {
    final List<String> items = <String>[
      for (final Object? item in value)
        if (item != null) _toParamString(item),
    ];
    if (items.isEmpty) {
      return <String, Object?>{};
    }
    if (explode) {
      return <String, Object?>{name: items};
    }
    const Map<String, String> delimiters = <String, String>{
      'form': ',',
      'spaceDelimited': ' ',
      'pipeDelimited': '|',
    };
    final String? delimiter = delimiters[style];
    if (delimiter != null) {
      return <String, Object?>{name: items.join(delimiter)};
    }
    return <String, Object?>{name: items};
  }

  if (value is bool) {
    return <String, Object?>{name: _toParamString(value)};
  }

  return <String, Object?>{name: value};
}

AuthCredential _credentialFromJsonString(String source) {
  final Object? decoded = jsonDecode(source);
  if (decoded is! Map) {
    throw ArgumentError('Invalid auth credential json: $source');
  }
  return _credentialFromMap(
    decoded.map((Object? key, Object? value) => MapEntry('$key', value)),
  );
}

AuthCredential _credentialFromMap(Map<String, Object?> data) {
  final String authTypeString =
      _readString(data['authType']) ?? _readString(data['auth_type']) ?? '';
  final AuthCredentialType authType =
      _authCredentialTypeFromString(authTypeString) ?? AuthCredentialType.http;

  return AuthCredential(
    authType: authType,
    resourceRef:
        _readString(data['resourceRef']) ?? _readString(data['resource_ref']),
    apiKey: _readString(data['apiKey']) ?? _readString(data['api_key']),
    http: _parseHttpAuth(data['http']),
    oauth2: _parseOAuth2(data['oauth2']),
    serviceAccount: _parseServiceAccount(
      data['serviceAccount'] ?? data['service_account'],
    ),
  );
}

AuthCredentialType? _authCredentialTypeFromString(String? value) {
  final String normalized = (value ?? '').toLowerCase();
  switch (normalized) {
    case 'apikey':
    case 'api_key':
      return AuthCredentialType.apiKey;
    case 'http':
      return AuthCredentialType.http;
    case 'oauth2':
      return AuthCredentialType.oauth2;
    case 'openidconnect':
    case 'open_id_connect':
    case 'openid_connect':
      return AuthCredentialType.openIdConnect;
    case 'serviceaccount':
    case 'service_account':
      return AuthCredentialType.serviceAccount;
  }
  return null;
}

HttpAuth? _parseHttpAuth(Object? value) {
  if (value is HttpAuth) {
    return value;
  }
  final Map<String, Object?> map = _readMap(value);
  if (map.isEmpty) {
    return null;
  }

  final Map<String, Object?> credentials = _readMap(map['credentials']);
  final Map<String, String> additionalHeaders = <String, String>{};
  final Map<String, Object?> headers = _readMap(
    map['additionalHeaders'] ?? map['additional_headers'],
  );
  for (final MapEntry<String, Object?> entry in headers.entries) {
    additionalHeaders[entry.key] = '${entry.value ?? ''}';
  }

  return HttpAuth(
    scheme: _readString(map['scheme']) ?? 'bearer',
    credentials: HttpCredentials(
      username: _readString(credentials['username']),
      password: _readString(credentials['password']),
      token: _readString(credentials['token']),
    ),
    additionalHeaders: additionalHeaders,
  );
}

OAuth2Auth? _parseOAuth2(Object? value) {
  if (value is OAuth2Auth) {
    return value;
  }
  final Map<String, Object?> map = _readMap(value);
  if (map.isEmpty) {
    return null;
  }

  return OAuth2Auth(
    clientId: _readString(map['clientId']) ?? _readString(map['client_id']),
    clientSecret:
        _readString(map['clientSecret']) ?? _readString(map['client_secret']),
    authUri: _readString(map['authUri']) ?? _readString(map['auth_uri']),
    nonce: _readString(map['nonce']),
    state: _readString(map['state']),
    redirectUri:
        _readString(map['redirectUri']) ?? _readString(map['redirect_uri']),
    authResponseUri:
        _readString(map['authResponseUri']) ??
        _readString(map['auth_response_uri']),
    authCode: _readString(map['authCode']) ?? _readString(map['auth_code']),
    accessToken:
        _readString(map['accessToken']) ?? _readString(map['access_token']),
    refreshToken:
        _readString(map['refreshToken']) ?? _readString(map['refresh_token']),
    expiresAt: _readInt(map['expiresAt']) ?? _readInt(map['expires_at']),
    expiresIn: _readInt(map['expiresIn']) ?? _readInt(map['expires_in']),
    audience: _readString(map['audience']),
    codeVerifier:
        _readString(map['codeVerifier']) ?? _readString(map['code_verifier']),
    codeChallengeMethod:
        _readString(map['codeChallengeMethod']) ??
        _readString(map['code_challenge_method']),
    tokenEndpointAuthMethod:
        _readString(map['tokenEndpointAuthMethod']) ??
        _readString(map['token_endpoint_auth_method']) ??
        'client_secret_basic',
  );
}

ServiceAccountAuth? _parseServiceAccount(Object? value) {
  if (value is ServiceAccountAuth) {
    return value;
  }
  final Map<String, Object?> map = _readMap(value);
  if (map.isEmpty) {
    return null;
  }

  final Map<String, Object?> credentialMap = _readMap(
    map['serviceAccountCredential'] ?? map['service_account_credential'],
  );
  ServiceAccountCredential? credential;
  if (credentialMap.isNotEmpty) {
    credential = ServiceAccountCredential(
      projectId:
          _readString(credentialMap['projectId']) ??
          _readString(credentialMap['project_id']) ??
          '',
      privateKeyId:
          _readString(credentialMap['privateKeyId']) ??
          _readString(credentialMap['private_key_id']) ??
          '',
      privateKey:
          _readString(credentialMap['privateKey']) ??
          _readString(credentialMap['private_key']) ??
          '',
      clientEmail:
          _readString(credentialMap['clientEmail']) ??
          _readString(credentialMap['client_email']) ??
          '',
      clientId:
          _readString(credentialMap['clientId']) ??
          _readString(credentialMap['client_id']) ??
          '',
      authUri:
          _readString(credentialMap['authUri']) ??
          _readString(credentialMap['auth_uri']) ??
          '',
      tokenUri:
          _readString(credentialMap['tokenUri']) ??
          _readString(credentialMap['token_uri']) ??
          '',
    );
  }

  final List<String> scopes = _readList(
    map['scopes'],
  ).map((Object? value) => '$value').toList(growable: false);
  return ServiceAccountAuth(
    serviceAccountCredential: credential,
    scopes: scopes,
    useDefaultCredential: _readBool(
      map['useDefaultCredential'] ?? map['use_default_credential'],
    ),
    useIdToken: _readBool(map['useIdToken'] ?? map['use_id_token']),
    audience: _readString(map['audience']),
  );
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

int? _readInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value);
  }
  return null;
}

bool _readBool(Object? value) {
  if (value is bool) {
    return value;
  }
  if (value is num) {
    return value != 0;
  }
  if (value is String) {
    final String normalized = value.toLowerCase();
    return normalized == 'true' || normalized == '1';
  }
  return false;
}

String? _extractCharsetFromMimeType(String mimeType) {
  try {
    final ContentType parsed = ContentType.parse(mimeType);
    if (parsed.charset != null && parsed.charset!.trim().isNotEmpty) {
      return parsed.charset!.trim();
    }
  } catch (_) {
    // Fall back to manual parameter parsing below.
  }
  final RegExpMatch? match = RegExp(
    r';\s*charset\s*=\s*"?([^";\s]+)"?',
    caseSensitive: false,
  ).firstMatch(mimeType);
  return match?.group(1)?.trim();
}

Encoding? _resolveCharsetEncoding(String charset) {
  final String normalized = charset.trim().toLowerCase();
  if (normalized.isEmpty) {
    return null;
  }
  final Encoding? byName = Encoding.getByName(normalized);
  if (byName != null) {
    return byName;
  }
  switch (normalized) {
    case 'utf8':
    case 'utf-8':
      return utf8;
    case 'latin1':
    case 'latin-1':
    case 'iso-8859-1':
    case 'iso_8859-1':
      return latin1;
    case 'ascii':
    case 'us-ascii':
      return ascii;
    default:
      return null;
  }
}
