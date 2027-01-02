/// Service registry and factory wiring for CLI-configured backends.
library;

import 'dart:io';

import 'package:adk_dart/src/a2a/utils/bounded_task_store.dart';
import 'package:adk_dart/src/artifacts/base_artifact_service.dart';
import 'package:adk_dart/src/artifacts/file_artifact_service.dart';
import 'package:adk_dart/src/artifacts/gcs_artifact_service.dart';
import 'package:adk_dart/src/artifacts/in_memory_artifact_service.dart';
import 'package:adk_dart/src/memory/base_memory_service.dart';
import 'package:adk_dart/src/memory/in_memory_memory_service.dart';
import 'package:adk_dart/src/memory/mongodb_memory_service.dart';
import 'package:adk_dart/src/memory/sqlite_memory_service.dart';
import 'package:adk_dart/src/memory/vertex_ai_memory_bank_service.dart';
import 'package:adk_dart/src/memory/vertex_ai_rag_memory_service.dart';
import 'package:adk_dart/src/sessions/base_session_service.dart';
import 'package:adk_dart/src/sessions/database_session_service.dart';
import 'package:adk_dart/src/sessions/in_memory_session_service.dart';
import 'package:adk_dart/src/sessions/mongodb_session_service.dart';
import 'package:adk_dart/src/sessions/sqlite_session_service.dart';
import 'package:adk_dart/src/sessions/vertex_ai_session_service.dart';
import 'package:adk_dart/src/tools/_google_access_token.dart';
import 'package:adk_dart/src/utils/yaml_utils.dart';
import 'utils/envs.dart';

/// Factory signature used to build services from URI-based configuration.
typedef ServiceFactory<T> =
    T Function(String uri, {Map<String, Object?>? kwargs});

/// Registry of URI-scheme factories for session, artifact, and memory services.
class ServiceRegistry {
  final Map<String, ServiceFactory<BaseSessionService>> _sessionFactories =
      <String, ServiceFactory<BaseSessionService>>{};
  final Map<String, ServiceFactory<BaseArtifactService>> _artifactFactories =
      <String, ServiceFactory<BaseArtifactService>>{};
  final Map<String, ServiceFactory<BaseMemoryService>> _memoryFactories =
      <String, ServiceFactory<BaseMemoryService>>{};
  final Map<String, ServiceFactory<A2aTaskStore>> _taskStoreFactories =
      <String, ServiceFactory<A2aTaskStore>>{};

  /// Registers a session service [factory] for URI [scheme].
  void registerSessionService(
    String scheme,
    ServiceFactory<BaseSessionService> factory,
  ) {
    _sessionFactories[scheme] = factory;
  }

  /// Registers an artifact service [factory] for URI [scheme].
  void registerArtifactService(
    String scheme,
    ServiceFactory<BaseArtifactService> factory,
  ) {
    _artifactFactories[scheme] = factory;
  }

  /// Registers a memory service [factory] for URI [scheme].
  void registerMemoryService(
    String scheme,
    ServiceFactory<BaseMemoryService> factory,
  ) {
    _memoryFactories[scheme] = factory;
  }

  /// Registers an A2A task store [factory] for URI [scheme].
  void registerTaskStoreService(
    String scheme,
    ServiceFactory<A2aTaskStore> factory,
  ) {
    _taskStoreFactories[scheme] = factory;
  }

  /// Creates a session service for [uri], or `null` when unregistered.
  BaseSessionService? createSessionService(
    String uri, {
    Map<String, Object?>? kwargs,
  }) {
    final String scheme = _uriScheme(uri);
    final ServiceFactory<BaseSessionService>? factory =
        _sessionFactories[scheme];
    if (factory == null) {
      return null;
    }
    return factory(uri, kwargs: kwargs);
  }

  /// Creates an artifact service for [uri], or `null` when unregistered.
  BaseArtifactService? createArtifactService(
    String uri, {
    Map<String, Object?>? kwargs,
  }) {
    final String scheme = _uriScheme(uri);
    final ServiceFactory<BaseArtifactService>? factory =
        _artifactFactories[scheme];
    if (factory == null) {
      return null;
    }
    return factory(uri, kwargs: kwargs);
  }

  /// Creates a memory service for [uri], or `null` when unregistered.
  BaseMemoryService? createMemoryService(
    String uri, {
    Map<String, Object?>? kwargs,
  }) {
    final String scheme = _uriScheme(uri);
    final ServiceFactory<BaseMemoryService>? factory = _memoryFactories[scheme];
    if (factory == null) {
      return null;
    }
    return factory(uri, kwargs: kwargs);
  }

  /// Creates an A2A task store for [uri], or `null` when unregistered.
  A2aTaskStore? createTaskStoreService(
    String uri, {
    Map<String, Object?>? kwargs,
  }) {
    final String scheme = _uriScheme(uri);
    final ServiceFactory<A2aTaskStore>? factory = _taskStoreFactories[scheme];
    if (factory == null) {
      return null;
    }
    return factory(uri, kwargs: kwargs);
  }
}

ServiceRegistry? _serviceRegistryInstance;
final Map<String, ServiceFactory<Object>> _customYamlClassFactories =
    <String, ServiceFactory<Object>>{};

/// Returns the global [ServiceRegistry] instance with built-ins registered.
ServiceRegistry getServiceRegistry() {
  _serviceRegistryInstance ??= ServiceRegistry().._registerBuiltinServices();
  return _serviceRegistryInstance!;
}

/// Resets global registry state for isolated tests.
void resetServiceRegistryForTest() {
  _serviceRegistryInstance = null;
  _customYamlClassFactories.clear();
}

/// Registers a custom YAML-instantiable class [factory] for [classPath].
void registerServiceClassFactory(
  String classPath,
  ServiceFactory<Object> factory,
) {
  _customYamlClassFactories[classPath] = factory;
}

/// Instantiates a previously registered class factory for [classPath].
///
/// Returns `null` when no class factory has been registered.
Object? instantiateRegisteredClassFactory(
  String classPath, {
  String? uri,
  Map<String, Object?>? kwargs,
}) {
  final ServiceFactory<Object>? factory = _customYamlClassFactories[classPath];
  if (factory == null) {
    return null;
  }
  return factory(uri ?? classPath, kwargs: kwargs);
}

/// Loads service registrations from `services.yaml` files under [agentsDir].
void loadServicesModule(String agentsDir, {ServiceRegistry? registry}) {
  final Directory directory = Directory(agentsDir);
  if (!directory.existsSync()) {
    return;
  }

  final List<String> yamlNames = <String>['services.yaml', 'services.yml'];
  for (final String fileName in yamlNames) {
    final File file = File(
      '${directory.path}${Platform.pathSeparator}$fileName',
    );
    if (!file.existsSync()) {
      continue;
    }
    final Object? decoded = loadYamlFile(file.path);
    if (decoded is Map) {
      _registerServicesFromYamlConfig(
        decoded.map((Object? key, Object? value) => MapEntry('$key', value)),
        registry ?? getServiceRegistry(),
      );
    }
  }
}

/// Built-in service registration helpers attached to [ServiceRegistry].
extension on ServiceRegistry {
  void _registerBuiltinServices() {
    registerSessionService('memory', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      return InMemorySessionService();
    });

    registerSessionService('agentengine', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      final Uri parsed = Uri.parse(uri);
      final Map<String, Object?> params = _parseAgentEngineKwargs(
        '${parsed.authority}${parsed.path}',
        kwargs?['agents_dir'] as String?,
      );
      return VertexAiSessionService(
        project: params['project'] as String?,
        location: params['location'] as String?,
        agentEngineId: params['agent_engine_id'] as String?,
      );
    });

    registerSessionService('sqlite', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      final Uri parsed = Uri.parse(uri);
      final String dbPath = parsed.path;
      if (dbPath.isEmpty || dbPath == '/') {
        return InMemorySessionService();
      }
      return SqliteSessionService(uri);
    });

    registerSessionService('postgresql', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      return _createNetworkDatabaseSessionService('postgresql', uri);
    });
    registerSessionService('mysql', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      return _createNetworkDatabaseSessionService('mysql', uri);
    });
    registerSessionService('mongodb', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      return MongoDbSessionService(
        dbUrl: uri,
        databaseName: kwargs?['database_name'] as String?,
      );
    });
    registerSessionService('mongodb+srv', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      return MongoDbSessionService(
        dbUrl: uri,
        databaseName: kwargs?['database_name'] as String?,
      );
    });

    registerArtifactService('memory', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      return InMemoryArtifactService();
    });

    registerArtifactService('gs', (String uri, {Map<String, Object?>? kwargs}) {
      final Uri parsed = Uri.parse(uri);
      return GcsArtifactService(
        _resolveGsBucketName(parsed),
        httpRequestProvider: sendGcsArtifactHttpRequest,
        authHeadersProvider: resolveGcsArtifactAuthHeaders,
      );
    });

    registerArtifactService('file', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      final Uri parsed = Uri.parse(uri);
      if (parsed.authority.isNotEmpty && parsed.authority != 'localhost') {
        throw ArgumentError(
          'file:// artifact URIs must reference the local filesystem.',
        );
      }
      final String rawPath = uri
          .substring(parsed.scheme.length + 1)
          .replaceFirst(RegExp(r'^//[^/]*'), '');
      if (rawPath.isEmpty) {
        throw ArgumentError(
          'file:// artifact URIs must include a path component.',
        );
      }
      return FileArtifactService(Uri.decodeFull(parsed.path));
    });

    registerMemoryService('memory', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      return InMemoryMemoryService();
    });

    registerMemoryService('sqlite', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      final Uri parsed = Uri.parse(uri);
      final String dbPath = parsed.path;
      if (dbPath.isEmpty || dbPath == '/') {
        return InMemoryMemoryService();
      }
      return SqliteMemoryService(uri);
    });

    registerMemoryService('rag', (String uri, {Map<String, Object?>? kwargs}) {
      final String ragCorpus = Uri.parse(uri).authority;
      if (ragCorpus.isEmpty) {
        throw ArgumentError('Rag corpus can not be empty.');
      }

      final String agentsDir = '${kwargs?['agents_dir'] ?? ''}';
      final (String project, String location) = _loadGcpConfig(
        agentsDir: agentsDir,
        serviceName: 'RAG memory service',
      );
      return VertexAiRagMemoryService(
        ragCorpus:
            'projects/$project/locations/$location/ragCorpora/$ragCorpus',
      );
    });

    registerMemoryService('agentengine', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      final Uri parsed = Uri.parse(uri);
      final Map<String, Object?> params = _parseAgentEngineKwargs(
        '${parsed.authority}${parsed.path}',
        kwargs?['agents_dir'] as String?,
      );
      return VertexAiMemoryBankService(
        project: params['project'] as String?,
        location: params['location'] as String?,
        agentEngineId: params['agent_engine_id'] as String,
      );
    });

    registerMemoryService('mongodb', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      return _createMongoDbMemoryService(uri, kwargs: kwargs);
    });
    registerMemoryService('mongodb+srv', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      return _createMongoDbMemoryService(uri, kwargs: kwargs);
    });

    registerTaskStoreService('memory', (
      String uri, {
      Map<String, Object?>? kwargs,
    }) {
      return BoundedA2aTaskStore(InMemoryA2aTaskStore());
    });
    for (final String scheme in const <String>[
      'sqlite',
      'postgresql',
      'mysql',
    ]) {
      registerTaskStoreService(scheme, (
        String uri, {
        Map<String, Object?>? kwargs,
      }) {
        return BoundedA2aTaskStore(InMemoryA2aTaskStore());
      });
    }
  }
}

/// Sends an HTTP request for Google Cloud Storage artifact operations.
Future<GcsArtifactHttpResponse> sendGcsArtifactHttpRequest(
  GcsArtifactHttpRequest request,
) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest rawRequest = await client.openUrl(
      request.method,
      request.uri,
    );
    request.headers.forEach(rawRequest.headers.set);
    if (request.bodyBytes.isNotEmpty) {
      rawRequest.add(request.bodyBytes);
    }

    final HttpClientResponse response = await rawRequest.close();
    final List<int> bodyBytes = await response.fold<List<int>>(<int>[], (
      List<int> previous,
      List<int> element,
    ) {
      previous.addAll(element);
      return previous;
    });
    final Map<String, String> headers = <String, String>{};
    response.headers.forEach((String name, List<String> values) {
      if (values.isNotEmpty) {
        headers[name] = values.join(',');
      }
    });

    return GcsArtifactHttpResponse(
      statusCode: response.statusCode,
      headers: headers,
      bodyBytes: bodyBytes,
    );
  } finally {
    client.close(force: true);
  }
}

/// Resolves Google Cloud Storage authorization headers.
Future<Map<String, String>> resolveGcsArtifactAuthHeaders() async {
  String? nonEmpty(String? v) => (v != null && v.isNotEmpty) ? v : null;
  final String? cliToken =
      nonEmpty(getCliEnvironmentValue('GOOGLE_OAUTH_ACCESS_TOKEN')) ??
      nonEmpty(getCliEnvironmentValue('GOOGLE_ACCESS_TOKEN')) ??
      nonEmpty(getCliEnvironmentValue('ACCESS_TOKEN'));
  final String token = cliToken != null && cliToken.isNotEmpty
      ? cliToken
      : await resolveDefaultGoogleAccessToken(
          scopes: const <String>[
            'https://www.googleapis.com/auth/devstorage.read_write',
          ],
        );
  return <String, String>{
    HttpHeaders.authorizationHeader: 'Bearer $token',
    HttpHeaders.acceptHeader: ContentType.json.mimeType,
    HttpHeaders.contentTypeHeader: ContentType.json.mimeType,
  };
}

String _resolveGsBucketName(Uri parsed) {
  final String authority = parsed.authority.trim();
  if (authority.isNotEmpty) {
    return authority;
  }

  final List<String> segments = parsed.pathSegments
      .map((String value) => value.trim())
      .where((String value) => value.isNotEmpty)
      .toList(growable: false);
  if (segments.isNotEmpty) {
    return Uri.decodeComponent(segments.first);
  }
  throw ArgumentError(
    'gs:// artifact URIs must include a bucket name. '
    'Example: gs://my-bucket',
  );
}

String _uriScheme(String uri) {
  final int schemeSep = uri.indexOf('://');
  if (schemeSep > 0) {
    return uri.substring(0, schemeSep).toLowerCase();
  }
  final Uri parsed = Uri.parse(uri);
  return parsed.scheme;
}

String? _extractMongoDatabaseFromUri(String uri) {
  final int schemeEnd = uri.indexOf('://');
  if (schemeEnd < 0) {
    return null;
  }
  final String afterScheme = uri.substring(schemeEnd + 3);
  final int slashIndex = afterScheme.indexOf('/');
  if (slashIndex < 0) {
    return null;
  }
  String pathPart = afterScheme.substring(slashIndex + 1);
  final int queryIndex = pathPart.indexOf('?');
  if (queryIndex >= 0) {
    pathPart = pathPart.substring(0, queryIndex);
  }
  final String trimmedPath = pathPart.replaceAll(RegExp(r'^/+|/+$'), '').trim();
  if (trimmedPath.isEmpty) {
    return null;
  }
  return Uri.decodeComponent(trimmedPath);
}

BaseMemoryService _createMongoDbMemoryService(
  String uri, {
  Map<String, Object?>? kwargs,
}) {
  final String? explicitDb = (kwargs?['database_name'] as String?)?.trim();
  final String dbName = (explicitDb != null && explicitDb.isNotEmpty)
      ? explicitDb
      : (_extractMongoDatabaseFromUri(uri) ?? 'adk_memories');
  return MongoDbMemoryService(
    databaseName: dbName,
    connectionString: uri,
  );
}

BaseSessionService _createNetworkDatabaseSessionService(
  String scheme,
  String dbUrl,
) {
  try {
    return DatabaseSessionService(dbUrl);
  } catch (error) {
    throw StateError(
      'Failed to initialize `$scheme://` session backend for URI `$dbUrl`: $error',
    );
  }
}

(String, String) _loadGcpConfig({
  required String agentsDir,
  required String serviceName,
}) {
  if (agentsDir.trim().isEmpty) {
    throw ArgumentError('agents_dir must be provided for $serviceName');
  }
  loadDotenvForAgent('', agentsDir);
  final String? project = getCliEnvironmentValue('GOOGLE_CLOUD_PROJECT');
  final String? location = getCliEnvironmentValue('GOOGLE_CLOUD_LOCATION');
  if (project == null ||
      project.isEmpty ||
      location == null ||
      location.isEmpty) {
    throw StateError('GOOGLE_CLOUD_PROJECT or GOOGLE_CLOUD_LOCATION not set.');
  }
  return (project, location);
}

Map<String, Object?> _parseAgentEngineKwargs(
  String uriPart,
  String? agentsDir,
) {
  if (uriPart.trim().isEmpty) {
    throw ArgumentError(
      'Agent engine resource name or resource id cannot be empty.',
    );
  }

  if (!uriPart.contains('/')) {
    final (String project, String location) = _loadGcpConfig(
      agentsDir: agentsDir ?? '',
      serviceName: 'short-form agent engine IDs',
    );
    return <String, Object?>{
      'project': project,
      'location': location,
      'agent_engine_id': uriPart,
    };
  }

  final List<String> parts = uriPart.split('/');
  if (!(parts.length == 6 &&
      parts[0] == 'projects' &&
      parts[2] == 'locations' &&
      parts[4] == 'reasoningEngines')) {
    throw ArgumentError(
      'Agent engine resource name is mal-formatted. It should be of format: '
      'projects/{project_id}/locations/{location}/reasoningEngines/{resource_id}',
    );
  }
  return <String, Object?>{
    'project': parts[1],
    'location': parts[3],
    'agent_engine_id': parts[5],
  };
}

void _registerServicesFromYamlConfig(
  Map<String, Object?> config,
  ServiceRegistry registry,
) {
  final Object? rawServices = config['services'];
  if (rawServices is! List) {
    return;
  }

  for (final Object? item in rawServices) {
    if (item is! Map) {
      continue;
    }
    final Map<String, Object?> serviceConfig = item.map(
      (Object? key, Object? value) => MapEntry('$key', value),
    );
    final String scheme = '${serviceConfig['scheme'] ?? ''}'.trim();
    final String serviceType = '${serviceConfig['type'] ?? ''}'.trim();
    final String classPath = '${serviceConfig['class'] ?? ''}'.trim();
    if (scheme.isEmpty || serviceType.isEmpty || classPath.isEmpty) {
      continue;
    }

    final ServiceFactory<Object>? genericFactory =
        _customYamlClassFactories[classPath];
    if (genericFactory == null) {
      continue;
    }

    switch (serviceType) {
      case 'session':
        registry.registerSessionService(scheme, (
          String uri, {
          Map<String, Object?>? kwargs,
        }) {
          final Object service = genericFactory(uri, kwargs: kwargs);
          if (service is! BaseSessionService) {
            throw ArgumentError(
              '$classPath does not produce a BaseSessionService.',
            );
          }
          return service;
        });
      case 'artifact':
        registry.registerArtifactService(scheme, (
          String uri, {
          Map<String, Object?>? kwargs,
        }) {
          final Object service = genericFactory(uri, kwargs: kwargs);
          if (service is! BaseArtifactService) {
            throw ArgumentError(
              '$classPath does not produce a BaseArtifactService.',
            );
          }
          return service;
        });
      case 'memory':
        registry.registerMemoryService(scheme, (
          String uri, {
          Map<String, Object?>? kwargs,
        }) {
          final Object service = genericFactory(uri, kwargs: kwargs);
          if (service is! BaseMemoryService) {
            throw ArgumentError(
              '$classPath does not produce a BaseMemoryService.',
            );
          }
          return service;
        });
      case 'task_store':
        registry.registerTaskStoreService(scheme, (
          String uri, {
          Map<String, Object?>? kwargs,
        }) {
          final Object service = genericFactory(uri, kwargs: kwargs);
          if (service is! A2aTaskStore) {
            throw ArgumentError(
              '$classPath does not produce an A2aTaskStore.',
            );
          }
          return service;
        });
      default:
        continue;
    }
  }
}
