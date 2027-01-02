/// Vertex AI RAG-backed memory service and retrieval models.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;

import '../events/event.dart';
import '../events/rewind_events.dart';
import '../models/llm_request.dart' show HttpOptions;
import '../sessions/session.dart';
import '../types/content.dart';
import '../utils/system_environment/system_environment.dart';
import '_utils.dart';
import 'base_memory_service.dart';
import 'memory_entry.dart';

const String _memoryDisplayNamePrefix = 'adk-memory-v1';

/// Default per-request HTTP timeout (in milliseconds) for Vertex AI RAG clients.
const int defaultVertexAiRagHttpTimeoutMs = 60000;

/// One RAG corpus resource reference.
class VertexRagStoreRagResource {
  /// Creates a RAG resource descriptor.
  VertexRagStoreRagResource({required this.ragCorpus, this.ragFileIds});

  /// Full corpus resource name.
  final String ragCorpus;

  /// Optional list of bare RAG file IDs to scope retrieval within [ragCorpus].
  final List<String>? ragFileIds;
}

/// RAG store configuration used for retrieval queries.
class VertexRagStore {
  /// Creates a RAG store configuration.
  VertexRagStore({
    this.ragResources,
    this.ragCorpora,
    this.similarityTopK,
    this.vectorDistanceThreshold,
  });

  /// Explicit resource descriptors for retrieval.
  final List<VertexRagStoreRagResource>? ragResources;

  /// Optional corpus names for retrieval.
  final List<String>? ragCorpora;

  /// Optional top-K limit.
  final int? similarityTopK;

  /// Optional vector distance threshold.
  final double? vectorDistanceThreshold;
}

/// One retrieval context returned from Vertex AI RAG.
class VertexAiRagContext {
  /// Creates a retrieval context.
  VertexAiRagContext({
    required this.sourceDisplayName,
    required this.text,
    this.vectorDistance,
  });

  /// Source display name attached to the context.
  final String sourceDisplayName;

  /// Retrieved text.
  final String text;

  /// Optional vector distance score.
  final double? vectorDistance;
}

/// Retrieval result container for RAG contexts.
class VertexAiRagRetrievalResponse {
  /// Creates a retrieval response.
  VertexAiRagRetrievalResponse({List<VertexAiRagContext>? contexts})
    : contexts = contexts ?? <VertexAiRagContext>[];

  /// Retrieved contexts.
  final List<VertexAiRagContext> contexts;
}

/// Metadata for a single file stored in a Vertex AI RAG corpus.
class VertexAiRagFile {
  /// Creates a RAG file descriptor.
  VertexAiRagFile({required this.name, this.displayName = ''});

  /// Full resource name of the RAG file.
  final String name;

  /// Source display name attached to the RAG file.
  final String displayName;
}

/// Paginated response returned by [VertexAiRagFileListingClient.listFiles].
class VertexAiRagListFilesResponse {
  /// Creates a list-files response.
  VertexAiRagListFilesResponse({
    List<VertexAiRagFile>? ragFiles,
    this.nextPageToken,
  }) : ragFiles = ragFiles ?? <VertexAiRagFile>[];

  /// Listed RAG files for the requested page.
  final List<VertexAiRagFile> ragFiles;

  /// Token for fetching the next page, if any.
  final String? nextPageToken;
}

/// Optional capability interface for RAG clients supporting file listing.
abstract class VertexAiRagFileListingClient {
  /// Lists files stored in [corpusName].
  Future<VertexAiRagListFilesResponse> listFiles({
    required String corpusName,
    int pageSize = 100,
    String? pageToken,
  });
}

/// Client contract for interacting with a RAG backend.
abstract class VertexAiRagClient {
  /// Uploads one text document to a RAG corpus.
  Future<void> uploadFile({
    required String corpusName,
    required String text,
    required String displayName,
  });

  /// Executes a retrieval query against configured corpora/resources.
  Future<VertexAiRagRetrievalResponse> retrievalQuery({
    required String text,
    List<VertexRagStoreRagResource>? ragResources,
    List<String>? ragCorpora,
    int? similarityTopK,
    double? vectorDistanceThreshold,
  });
}

/// In-memory RAG client used for local testing.
class InMemoryVertexAiRagClient
    implements VertexAiRagClient, VertexAiRagFileListingClient {
  final Map<String, List<_RagDocument>> _docsByCorpus =
      <String, List<_RagDocument>>{};
  int _nextFileSeq = 0;

  @override
  Future<void> uploadFile({
    required String corpusName,
    required String text,
    required String displayName,
  }) async {
    final List<_RagDocument> docs = _docsByCorpus.putIfAbsent(
      corpusName,
      () => <_RagDocument>[],
    );
    _nextFileSeq += 1;
    final String fileId = 'file_$_nextFileSeq';
    docs.add(
      _RagDocument(
        id: fileId,
        name: '$corpusName/ragFiles/$fileId',
        displayName: displayName,
        text: text,
      ),
    );
  }

  @override
  Future<VertexAiRagListFilesResponse> listFiles({
    required String corpusName,
    int pageSize = 100,
    String? pageToken,
  }) async {
    final List<_RagDocument> docs =
        _docsByCorpus[corpusName] ?? const <_RagDocument>[];
    final int offset = int.tryParse(pageToken ?? '0') ?? 0;
    final int end = (offset + pageSize) > docs.length
        ? docs.length
        : (offset + pageSize);
    final List<VertexAiRagFile> page = docs
        .sublist(offset, end)
        .map(
          (_RagDocument doc) => VertexAiRagFile(
            name: doc.name,
            displayName: doc.displayName,
          ),
        )
        .toList(growable: false);
    final String? nextToken = end < docs.length ? '$end' : null;
    return VertexAiRagListFilesResponse(
      ragFiles: page,
      nextPageToken: nextToken,
    );
  }

  @override
  Future<VertexAiRagRetrievalResponse> retrievalQuery({
    required String text,
    List<VertexRagStoreRagResource>? ragResources,
    List<String>? ragCorpora,
    int? similarityTopK,
    double? vectorDistanceThreshold,
  }) async {
    final Set<String> corpusNames = <String>{
      ...?ragCorpora,
      ...?ragResources?.map(
        (VertexRagStoreRagResource resource) => resource.ragCorpus,
      ),
    };
    final Map<String, Set<String>> allowedFileIdsByCorpus =
        <String, Set<String>>{};
    if (ragResources != null) {
      for (final VertexRagStoreRagResource resource in ragResources) {
        if (resource.ragFileIds != null) {
          allowedFileIdsByCorpus
              .putIfAbsent(resource.ragCorpus, () => <String>{})
              .addAll(resource.ragFileIds!);
        }
      }
    }

    final List<_RankedContext> ranked = <_RankedContext>[];
    final Iterable<MapEntry<String, List<_RagDocument>>> source =
        corpusNames.isEmpty
        ? _docsByCorpus.entries
        : _docsByCorpus.entries.where((
            MapEntry<String, List<_RagDocument>> entry,
          ) {
            return corpusNames.contains(entry.key);
          });

    for (final MapEntry<String, List<_RagDocument>> entry in source) {
      final Set<String>? allowedIds = allowedFileIdsByCorpus[entry.key];
      for (final _RagDocument doc in entry.value) {
        if (allowedIds != null && !allowedIds.contains(doc.id)) {
          continue;
        }
        final double overlap = _tokenOverlap(text, doc.text);
        final double distance = 1.0 - overlap;
        if (vectorDistanceThreshold != null &&
            distance > vectorDistanceThreshold) {
          continue;
        }
        ranked.add(
          _RankedContext(
            context: VertexAiRagContext(
              sourceDisplayName: doc.displayName,
              text: doc.text,
              vectorDistance: distance,
            ),
            distance: distance,
          ),
        );
      }
    }

    ranked.sort((_RankedContext a, _RankedContext b) {
      return a.distance.compareTo(b.distance);
    });

    final int takeCount = similarityTopK == null || similarityTopK <= 0
        ? ranked.length
        : similarityTopK;

    return VertexAiRagRetrievalResponse(
      contexts: ranked
          .take(takeCount)
          .map((_RankedContext item) => item.context)
          .toList(growable: false),
    );
  }
}

class _RagDocument {
  _RagDocument({
    required this.id,
    required this.name,
    required this.displayName,
    required this.text,
  });

  final String id;
  final String name;
  final String displayName;
  final String text;
}

class _RankedContext {
  _RankedContext({required this.context, required this.distance});

  final VertexAiRagContext context;
  final double distance;
}

/// Factory that constructs a [VertexAiRagClient] for a given GCP [project] and
/// [location].
typedef VertexAiRagClientFactory =
    VertexAiRagClient Function({String? project, String? location});

/// Factory that constructs a [VertexAiRagClient] with explicit [httpOptions].
typedef VertexAiRagClientWithOptionsFactory =
    VertexAiRagClient Function({
      String? project,
      String? location,
      HttpOptions? httpOptions,
    });

/// Memory service that stores sessions in a Vertex AI RAG corpus.
class VertexAiRagMemoryService extends BaseMemoryService {
  /// Creates a RAG-backed memory service.
  VertexAiRagMemoryService({
    String? ragCorpus,
    int? similarityTopK,
    double vectorDistanceThreshold = 10,
    String? project,
    String? location,
    Map<String, String>? environment,
    VertexAiRagClient? ragClient,
    this._ragClientFactory,
    this._ragClientWithOptionsFactory,
    HttpOptions? httpOptions,
  }) : _explicitRagClient = ragClient,
       _similarityTopK = similarityTopK,
       _httpOptions =
           httpOptions ?? HttpOptions(timeout: defaultVertexAiRagHttpTimeoutMs),
       _vertexRagStore = VertexRagStore(
         ragResources: (ragCorpus == null || ragCorpus.trim().isEmpty)
             ? <VertexRagStoreRagResource>[]
             : <VertexRagStoreRagResource>[
                 VertexRagStoreRagResource(ragCorpus: ragCorpus),
               ],
         similarityTopK: similarityTopK,
         vectorDistanceThreshold: vectorDistanceThreshold,
       ) {
    final Map<String, String> env = environment ?? readSystemEnvironment();
    String? resolvedProject = _nonEmptyOrNull(
      project ?? env['GOOGLE_CLOUD_PROJECT'],
    );
    String? resolvedLocation = _nonEmptyOrNull(
      location ?? env['GOOGLE_CLOUD_LOCATION'],
    );
    if ((resolvedProject == null || resolvedLocation == null) &&
        ragCorpus != null &&
        ragCorpus.startsWith('projects/')) {
      final List<String> parts = ragCorpus.split('/');
      if (parts.length >= 4 &&
          parts[0] == 'projects' &&
          parts[2] == 'locations') {
        resolvedProject ??= _nonEmptyOrNull(parts[1]);
        resolvedLocation ??= _nonEmptyOrNull(parts[3]);
      }
    }
    _project = resolvedProject;
    _location = resolvedLocation;
  }

  late final String? _project;
  late final String? _location;
  final int? _similarityTopK;
  final HttpOptions _httpOptions;
  final VertexAiRagClient? _explicitRagClient;
  final VertexAiRagClientFactory? _ragClientFactory;
  final VertexAiRagClientWithOptionsFactory? _ragClientWithOptionsFactory;
  late final VertexAiRagClient _defaultInMemoryClient =
      InMemoryVertexAiRagClient();
  final Expando<VertexAiRagClient> _apiClientPerZone =
      Expando<VertexAiRagClient>('VertexAiRagMemoryService._apiClientPerZone');
  final VertexRagStore _vertexRagStore;

  /// Optional global factory registered by platform bootstrap code (for
  /// example wiring `RestVertexAiRagClient`) so cloud-configured services use
  /// live REST calls without leaking `dart:io` into web bundles.
  static VertexAiRagClientWithOptionsFactory? defaultClientFactory;

  /// Resolved Google Cloud project ID, if configured.
  String? get project => _project;

  /// Resolved Google Cloud location, if configured.
  String? get location => _location;

  /// Default HTTP options passed to clients built via
  /// [VertexAiRagClientWithOptionsFactory].
  HttpOptions get httpOptions => _httpOptions;

  VertexAiRagClient _getApiClient() {
    if (_explicitRagClient != null) {
      return _explicitRagClient;
    }
    final bool canUseGlobalDefault =
        defaultClientFactory != null &&
        _project != null &&
        _location != null;
    if (_ragClientFactory == null &&
        _ragClientWithOptionsFactory == null &&
        !canUseGlobalDefault) {
      return _defaultInMemoryClient;
    }
    final Zone currentZone = Zone.current;
    VertexAiRagClient? client = _apiClientPerZone[currentZone];
    if (client == null) {
      client = _buildApiClient();
      _apiClientPerZone[currentZone] = client;
    }
    return client;
  }

  VertexAiRagClient _buildApiClient() {
    final VertexAiRagClientWithOptionsFactory? withOptionsFactory =
        _ragClientWithOptionsFactory;
    if (withOptionsFactory != null) {
      return withOptionsFactory(
        project: _project,
        location: _location,
        httpOptions: _httpOptions,
      );
    }
    if (_ragClientFactory != null) {
      return _ragClientFactory(project: _project, location: _location);
    }
    return defaultClientFactory!(
      project: _project,
      location: _location,
      httpOptions: _httpOptions,
    );
  }

  @override
  Future<void> addSessionToMemory(
    Session session, {
    Map<String, Object?>? customMetadata,
  }) async {
    final StringBuffer output = StringBuffer();
    for (final Event event in applyRewinds(session.events)) {
      final Content? content = event.content;
      if (content == null || content.parts.isEmpty) {
        continue;
      }

      final List<String> textParts = content.parts
          .where((Part part) => part.text != null && !part.thought)
          .map((Part part) => part.text!.replaceAll('\n', ' '))
          .where((String value) => value.isNotEmpty)
          .toList(growable: false);

      if (textParts.isEmpty) {
        continue;
      }

      final Map<String, Object?> row = <String, Object?>{
        'author': event.author,
        'timestamp': event.timestamp,
        'text': textParts.join('.'),
      };
      if (output.isNotEmpty) {
        output.writeln();
      }
      output.write(jsonEncode(row));
    }

    final List<VertexRagStoreRagResource>? resources =
        _vertexRagStore.ragResources;
    if (resources == null || resources.isEmpty) {
      throw ArgumentError('Rag resources must be set.');
    }

    final VertexAiRagClient client = _getApiClient();
    for (final VertexRagStoreRagResource ragResource in resources) {
      await client.uploadFile(
        corpusName: ragResource.ragCorpus,
        text: output.toString(),
        displayName: _buildSourceDisplayName(
          appName: session.appName,
          userId: session.userId,
          sessionId: session.id,
        ),
      );
    }
  }

  @override
  Future<SearchMemoryResponse> searchMemory({
    required String appName,
    required String userId,
    required String query,
  }) async {
    final List<VertexRagStoreRagResource>? resources =
        _vertexRagStore.ragResources;
    if (resources == null || resources.isEmpty) {
      throw ArgumentError('Rag resources must be set.');
    }
    final VertexAiRagClient client = _getApiClient();
    List<VertexRagStoreRagResource>? queryResources =
        _vertexRagStore.ragResources;
    if (client is VertexAiRagFileListingClient && queryResources != null) {
      final List<VertexRagStoreRagResource>? scoped =
          await _scopedRagResources(
            client: client as VertexAiRagFileListingClient,
            ragResources: queryResources,
            appName: appName,
            userId: userId,
          );
      if (scoped != null) {
        if (scoped.isEmpty) {
          return SearchMemoryResponse();
        }
        queryResources = scoped;
      }
    }
    final VertexAiRagRetrievalResponse response = await client.retrievalQuery(
      text: query,
      ragResources: queryResources,
      ragCorpora: _vertexRagStore.ragCorpora,
      similarityTopK: _similarityTopK ?? _vertexRagStore.similarityTopK,
      vectorDistanceThreshold: _vertexRagStore.vectorDistanceThreshold,
    );

    final LinkedHashMap<String, List<List<Event>>> sessionEventsMap =
        LinkedHashMap<String, List<List<Event>>>();

    for (final VertexAiRagContext context in response.contexts) {
      final _SourceDisplayName? source = _parseSourceDisplayName(
        context.sourceDisplayName,
      );
      if (source == null ||
          source.appName != appName ||
          source.userId != userId) {
        continue;
      }

      final List<Event> events = _eventsFromContextText(context.text);

      sessionEventsMap
          .putIfAbsent(source.sessionId, () => <List<Event>>[])
          .add(events);
    }

    final List<MemoryEntry> memoryResults = <MemoryEntry>[];
    sessionEventsMap.forEach((String _, List<List<Event>> eventLists) {
      for (final List<Event> events in _mergeEventLists(
        List<List<Event>>.from(eventLists),
      )) {
        events.sort((Event a, Event b) => a.timestamp.compareTo(b.timestamp));
        for (final Event event in events) {
          final Content? content = event.content;
          if (content == null) {
            continue;
          }
          memoryResults.add(
            MemoryEntry(
              author: event.author,
              content: content.copyWith(),
              timestamp: formatTimestamp(event.timestamp),
            ),
          );
        }
      }
    });

    return SearchMemoryResponse(memories: memoryResults);
  }
}

const int _ragFilePageSize = 100;
const int _maxRagFilePages = 10;

Future<List<VertexRagStoreRagResource>?> _scopedRagResources({
  required VertexAiRagFileListingClient client,
  required List<VertexRagStoreRagResource> ragResources,
  required String appName,
  required String userId,
}) async {
  final List<VertexRagStoreRagResource> scopedResources =
      <VertexRagStoreRagResource>[];
  for (final VertexRagStoreRagResource ragResource in ragResources) {
    final String ragCorpus = ragResource.ragCorpus;
    if (ragCorpus.isEmpty) {
      return null;
    }

    final List<String> ragFileIds = <String>[];
    String? pageToken;
    for (int page = 0; page < _maxRagFilePages; page += 1) {
      final VertexAiRagListFilesResponse response;
      try {
        response = await client.listFiles(
          corpusName: ragCorpus,
          pageSize: _ragFilePageSize,
          pageToken: pageToken,
        );
      } catch (error) {
        developer.log(
          'Listing files in $ragCorpus failed ($error); falling back to '
          'unscoped retrieval.',
          name: 'adk_dart.memory.vertex_ai_rag_memory_service',
          level: 900,
        );
        return null;
      }
      for (final VertexAiRagFile ragFile in response.ragFiles) {
        final _SourceDisplayName? source = _parseSourceDisplayName(
          ragFile.displayName,
        );
        if (source == null ||
            source.appName != appName ||
            source.userId != userId ||
            ragFile.name.isEmpty) {
          continue;
        }
        final int lastSlash = ragFile.name.lastIndexOf('/');
        final String fileId = lastSlash >= 0
            ? ragFile.name.substring(lastSlash + 1)
            : ragFile.name;
        if (fileId.isNotEmpty) {
          ragFileIds.add(fileId);
        }
      }
      pageToken = response.nextPageToken;
      if (pageToken == null || pageToken.isEmpty) {
        break;
      }
    }

    if (pageToken != null && pageToken.isNotEmpty) {
      developer.log(
        'Listing $ragCorpus did not finish within $_maxRagFilePages pages, '
        'so retrieval is not scoped to the requesting app and user.',
        name: 'adk_dart.memory.vertex_ai_rag_memory_service',
        level: 900,
      );
      return null;
    }

    if (ragFileIds.isNotEmpty) {
      scopedResources.add(
        VertexRagStoreRagResource(
          ragCorpus: ragCorpus,
          ragFileIds: ragFileIds,
        ),
      );
    }
  }
  return scopedResources;
}

class _SourceDisplayName {
  _SourceDisplayName({
    required this.appName,
    required this.userId,
    required this.sessionId,
  });

  final String appName;
  final String userId;
  final String sessionId;
}

String _buildSourceDisplayName({
  required String appName,
  required String userId,
  required String sessionId,
}) {
  return <String>[
    _memoryDisplayNamePrefix,
    _encodeDisplayNameSegment(appName),
    _encodeDisplayNameSegment(userId),
    _encodeDisplayNameSegment(sessionId),
  ].join('.');
}

_SourceDisplayName? _parseSourceDisplayName(String displayName) {
  return switch (displayName.split('.')) {
    [final prefix, final app, final user, final session]
        when prefix == _memoryDisplayNamePrefix =>
      _tryDecodeSourceDisplayName(app, user, session),
    [final prefix, ...] when prefix == _memoryDisplayNamePrefix => null,
    [final app, final user, final session] => _SourceDisplayName(
      appName: app,
      userId: user,
      sessionId: session,
    ),
    _ => null,
  };
}

_SourceDisplayName? _tryDecodeSourceDisplayName(
  String app,
  String user,
  String session,
) {
  try {
    return _SourceDisplayName(
      appName: _decodeDisplayNameSegment(app),
      userId: _decodeDisplayNameSegment(user),
      sessionId: _decodeDisplayNameSegment(session),
    );
  } on FormatException {
    return null;
  }
}

String _encodeDisplayNameSegment(String value) {
  return base64Url.encode(utf8.encode(value)).replaceAll('=', '');
}

String _decodeDisplayNameSegment(String value) {
  final int padding = (4 - value.length % 4) % 4;
  return utf8.decode(base64Url.decode('$value${''.padRight(padding, '=')}'));
}

List<Event> _eventsFromContextText(String text) {
  final List<Event> events = <Event>[];
  for (final String rawLine in text.split('\n')) {
    final String line = rawLine.trim();
    if (line.isEmpty) {
      continue;
    }

    try {
      final Object? decoded = jsonDecode(line);
      if (decoded is! Map) {
        continue;
      }
      final Map<Object?, Object?> map = decoded;
      final String author = '${map['author'] ?? ''}';
      final double timestamp = _parseTimestamp(map['timestamp']);
      final String body = '${map['text'] ?? ''}';
      events.add(
        Event(
          invocationId: 'memory_retrieval',
          author: author,
          timestamp: timestamp,
          content: Content(parts: <Part>[Part.text(body)]),
        ),
      );
    } on FormatException {
      continue;
    }
  }
  return events;
}

double _parseTimestamp(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value) ?? 0;
  }
  return 0;
}

List<List<Event>> _mergeEventLists(List<List<Event>> eventLists) {
  (double, String, String?) eventKey(Event event) {
    final Content? content = event.content;
    final String? text = (content != null && content.parts.isNotEmpty)
        ? content.parts.first.text
        : null;
    return (event.timestamp, event.author, text);
  }

  final List<List<Event>> merged = <List<Event>>[];
  while (eventLists.isNotEmpty) {
    final List<Event> current = eventLists.removeAt(0);
    final Set<double> currentTs = current
        .map((Event event) => event.timestamp)
        .toSet();
    final Set<(double, String, String?)> currentKeys = current
        .map(eventKey)
        .toSet();

    bool mergeFound = true;
    while (mergeFound) {
      mergeFound = false;
      final List<List<Event>> remaining = <List<Event>>[];
      for (final List<Event> other in eventLists) {
        final Set<double> otherTs = other
            .map((Event event) => event.timestamp)
            .toSet();
        if (currentTs.intersection(otherTs).isNotEmpty) {
          final List<Event> newEvents = other
              .where((Event event) => !currentKeys.contains(eventKey(event)))
              .toList(growable: false);
          current.addAll(newEvents);
          currentTs.addAll(newEvents.map((Event event) => event.timestamp));
          currentKeys.addAll(newEvents.map(eventKey));
          mergeFound = true;
        } else {
          remaining.add(other);
        }
      }
      eventLists = remaining;
    }

    merged.add(current);
  }
  return merged;
}

double _tokenOverlap(String query, String context) {
  final Set<String> queryTokens = _tokenize(query);
  final Set<String> contextTokens = _tokenize(context);
  if (queryTokens.isEmpty || contextTokens.isEmpty) {
    return 0.0;
  }

  int overlap = 0;
  for (final String token in queryTokens) {
    if (contextTokens.contains(token)) {
      overlap += 1;
    }
  }
  return overlap / queryTokens.length;
}

Set<String> _tokenize(String text) {
  return RegExp(r'[A-Za-z0-9]+')
      .allMatches(text.toLowerCase())
      .map((Match match) => match.group(0)!)
      .toSet();
}

String? _nonEmptyOrNull(String? value) {
  if (value == null || value.isEmpty) {
    return null;
  }
  return value;
}
