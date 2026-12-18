/// Google Cloud Firestore session and memory service integrations for ADK.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../errors/already_exists_error.dart';
import '../../errors/session_not_found_error.dart';
import '../../errors/stale_session_error.dart';
import '../../events/event.dart';
import '../../events/event_actions.dart';
import '../../events/rewind_events.dart';
import '../../events/ui_widget.dart';
import '../../memory/_utils.dart';
import '../../memory/base_memory_service.dart';
import '../../memory/memory_entry.dart';
import '../../platform/time.dart';
import '../../sessions/base_session_service.dart';
import '../../sessions/session.dart';
import '../../sessions/session_util.dart';
import '../../sessions/state.dart';
import '../../tools/_google_access_token.dart';
import '../../utils/client_labels_utils.dart';
import '../../utils/system_environment/system_environment.dart';
import '../../version.dart';
import '../../types/content.dart';
import '../../types/id.dart';

/// Default root collection name for Firestore session storage.
const String defaultFirestoreRootCollection = 'adk-session';

/// Default sessions subcollection name in Firestore.
const String defaultFirestoreSessionsCollection = 'sessions';

/// Default events subcollection name in Firestore.
const String defaultFirestoreEventsCollection = 'events';

/// Default app-scoped state collection name in Firestore.
const String defaultFirestoreAppStateCollection = 'app_states';

/// Default user-scoped state collection name in Firestore.
const String defaultFirestoreUserStateCollection = 'user_states';

/// Default memories collection name in Firestore.
const String defaultFirestoreMemoriesCollection = 'memories';

const String _staleSessionErrorMessage =
    'The session has been modified in storage since it was loaded. '
    'Please reload the session before appending more events.';

const String _nestedListKey = '_adk_list';
const String _escapedDictKey = '_adk_dict';

// Firestore allows at most 30 comparison values in an array_contains_any filter.
const int _maxQueryKeywords = 30;
// Firestore Standard Edition rejects query filter strings over 1500 bytes
// (UTF-8 length plus 1 byte), so cap ASCII [A-Za-z]+ tokens at 1499 chars.
const int _maxQueryKeywordLength = 1499;

bool _isFirestoreNative(Object? value) {
  return value == null ||
      value is bool ||
      value is int ||
      value is double ||
      value is String ||
      value is Uint8List ||
      value is DateTime;
}

String _encodeFirestoreKey(Object? key) {
  if (key is String) {
    return key;
  }
  final Object? safeKey = makeJsonSafeValue(key);
  return safeKey is String ? safeKey : '$safeKey';
}

/// Wraps arrays nested in arrays, which Firestore rejects, in one-key maps,
/// and coerces non-native values into JSON-safe forms.
Object? _encodeFirestoreValue(Object? value, {bool inList = false}) {
  if (value is Uint8List) {
    return value;
  }
  if (value is Map) {
    final Map<String, Object?> encoded = <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        _encodeFirestoreKey(entry.key): _encodeFirestoreValue(entry.value),
    };
    if (inList &&
        encoded.length == 1 &&
        (encoded.containsKey(_nestedListKey) ||
            encoded.containsKey(_escapedDictKey))) {
      return <String, Object?>{_escapedDictKey: encoded};
    }
    return encoded;
  }
  if (value is Iterable) {
    final List<Object?> items = value
        .map((Object? item) => _encodeFirestoreValue(item, inList: true))
        .toList();
    return inList ? <String, Object?>{_nestedListKey: items} : items;
  }
  if (_isFirestoreNative(value)) {
    return value;
  }
  return _encodeFirestoreValue(makeJsonSafeValue(value), inList: inList);
}

/// Encodes a Firestore document map so nested lists are wrapped in one-key maps.
Map<String, Object?> _encodeFirestoreMap(Map<String, Object?> data) {
  return <String, Object?>{
    for (final MapEntry<String, Object?> entry in data.entries)
      entry.key: _encodeFirestoreValue(entry.value),
  };
}

/// Unwraps nested-array and escaped-dict wrappers from a Firestore value.
Object? _decodeFirestoreValue(Object? value, {bool inList = false}) {
  if (value is Uint8List) {
    return Uint8List.fromList(value);
  }
  if (value is List) {
    return value
        .map((Object? item) => _decodeFirestoreValue(item, inList: true))
        .toList();
  }
  if (value is Map) {
    if (inList && value.length == 1) {
      final Object? innerList = value[_nestedListKey];
      if (innerList is List) {
        return innerList
            .map((Object? item) => _decodeFirestoreValue(item, inList: true))
            .toList();
      }
      final Object? innerDict = value[_escapedDictKey];
      if (innerDict is Map) {
        return <String, Object?>{
          for (final MapEntry<Object?, Object?> entry in innerDict.entries)
            '${entry.key}': _decodeFirestoreValue(entry.value),
        };
      }
    }
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': _decodeFirestoreValue(entry.value),
    };
  }
  return value;
}

/// Decodes a Firestore document map, unwrapping nested-array and escaped-dict wrappers.
Map<String, Object?> _decodeFirestoreMap(Map<String, Object?>? data) {
  if (data == null || data.isEmpty) {
    return <String, Object?>{};
  }
  return <String, Object?>{
    for (final MapEntry<String, Object?> entry in data.entries)
      entry.key: _decodeFirestoreValue(entry.value),
  };
}

void _rejectDirectlyNestedLists(Object? value, {bool inList = false}) {
  if (value is Uint8List) {
    return;
  }
  if (value is List) {
    if (inList) {
      throw ArgumentError(
        'Cannot convert an array value in an array value in Firestore.',
      );
    }
    for (final Object? item in value) {
      _rejectDirectlyNestedLists(item, inList: true);
    }
    return;
  }
  if (value is Map) {
    for (final Object? item in value.values) {
      _rejectDirectlyNestedLists(item, inList: false);
    }
  }
}

/// Standard English stop words excluded during Firestore memory keyword extraction.
const Set<String> englishStopWords = <String>{
  'a',
  'about',
  'above',
  'after',
  'again',
  'against',
  'all',
  'am',
  'an',
  'and',
  'any',
  'are',
  'as',
  'at',
  'be',
  'because',
  'been',
  'before',
  'being',
  'below',
  'between',
  'both',
  'but',
  'by',
  'can',
  'could',
  'did',
  'do',
  'does',
  'doing',
  'don',
  'down',
  'during',
  'each',
  'else',
  'few',
  'for',
  'from',
  'further',
  'had',
  'has',
  'have',
  'having',
  'he',
  'her',
  'here',
  'hers',
  'herself',
  'him',
  'himself',
  'his',
  'how',
  'i',
  'if',
  'in',
  'into',
  'is',
  'it',
  'its',
  'itself',
  'just',
  'may',
  'me',
  'might',
  'more',
  'most',
  'must',
  'my',
  'myself',
  'no',
  'nor',
  'not',
  'now',
  'of',
  'off',
  'on',
  'once',
  'only',
  'or',
  'other',
  'our',
  'ours',
  'ourselves',
  'out',
  'over',
  'own',
  's',
  'same',
  'shall',
  'she',
  'should',
  'so',
  'some',
  'such',
  't',
  'than',
  'that',
  'the',
  'their',
  'theirs',
  'them',
  'themselves',
  'then',
  'there',
  'these',
  'they',
  'this',
  'those',
  'through',
  'to',
  'too',
  'under',
  'until',
  'up',
  'very',
  'was',
  'we',
  'were',
  'what',
  'when',
  'where',
  'which',
  'who',
  'whom',
  'why',
  'will',
  'with',
  'would',
  'you',
  'your',
  'yours',
  'yourself',
  'yourselves',
};

/// Extracts lowercase alphabetic keywords from [text], filtering out [stopWords].
///
/// Defaults [stopWords] to [englishStopWords].
Set<String> extractKeywords(String text, {Set<String>? stopWords}) {
  final Set<String> activeStopWords = stopWords ?? englishStopWords;
  final RegExp wordPattern = RegExp(r'[A-Za-z]+');
  return wordPattern
      .allMatches(text.toLowerCase())
      .map((RegExpMatch match) => match.group(0)!)
      .where((String word) => !activeStopWords.contains(word))
      .toSet();
}

/// Filter operators supported by [FirestoreFieldFilter].
enum FirestoreFilterOperator {
  /// Equality comparison (`==`).
  equal('=='),

  /// Greater-than-or-equal comparison (`>=`).
  greaterThanOrEqual('>='),

  /// Membership check in an array (`array_contains`).
  arrayContains('array_contains'),

  /// Membership check for any candidate value in an array (`array_contains_any`).
  arrayContainsAny('array_contains_any');

  /// Creates a filter operator with its [wireValue].
  const FirestoreFilterOperator(this.wireValue);

  /// String representation of the operator.
  final String wireValue;
}

/// Single field filter predicate applied to a Firestore collection query.
class FirestoreFieldFilter {
  /// Creates a field filter on [field] using [operator] and [value].
  const FirestoreFieldFilter({
    required this.field,
    required this.operator,
    required this.value,
  });

  /// Document field name to evaluate.
  final String field;

  /// Comparison operator.
  final FirestoreFilterOperator operator;

  /// Target value compared against the document field.
  final Object? value;

  /// Evaluates whether [document] satisfies this filter.
  bool matches(Map<String, Object?> document) {
    final Object? actual = document[field];
    final Object? expected = value;
    switch (operator) {
      case FirestoreFilterOperator.equal:
        return actual == expected;
      case FirestoreFilterOperator.greaterThanOrEqual:
        final double? actualNum = _toEpochSeconds(actual);
        final double? expectedNum = _toEpochSeconds(expected);
        if (actualNum != null && expectedNum != null) {
          return actualNum >= expectedNum;
        }
        if (actual is Comparable && expected is Comparable) {
          try {
            return actual.compareTo(expected) >= 0;
          } catch (_) {
            return false;
          }
        }
        return false;
      case FirestoreFilterOperator.arrayContains:
        if (actual is Iterable) {
          return actual.contains(expected);
        }
        return false;
      case FirestoreFilterOperator.arrayContainsAny:
        if (actual is Iterable && expected is Iterable) {
          final Set<Object?> candidates = expected.toSet();
          return actual.any(candidates.contains);
        }
        return false;
    }
  }
}

/// Snapshot of a single Firestore document.
class FirestoreDocumentSnapshot {
  /// Creates a document snapshot for [path].
  FirestoreDocumentSnapshot({
    required this.path,
    Map<String, Object?>? data,
  }) : _data = data == null ? null : _deepCopyMap(data);

  /// Full slash-delimited document path.
  final String path;

  final Map<String, Object?>? _data;

  /// Document ID (the final segment of [path]).
  String get id => path.split('/').last;

  /// Whether the document exists in Firestore.
  bool get exists => _data != null;

  /// Returns a copy of the document fields, or `null` if the document does not exist.
  Map<String, Object?>? toMap() {
    final Map<String, Object?>? data = _data;
    return data == null ? null : _deepCopyMap(data);
  }
}

/// Injectable client interface for Google Cloud Firestore operations.
///
/// ```dart
/// final client = InMemoryFirestoreDatabaseClient();
/// await client.setDocument('app_states/my_app', {'theme': 'dark'});
/// final doc = await client.getDocument('app_states/my_app');
/// print(doc.toMap()); // {theme: dark}
/// ```
abstract class FirestoreDatabaseClient {
  /// Creates a Firestore database client.
  FirestoreDatabaseClient();

  /// Creates an in-memory [FirestoreDatabaseClient] suitable for local use and testing.
  factory FirestoreDatabaseClient.inMemory() = InMemoryFirestoreDatabaseClient;

  /// Reads a single document at [path].
  Future<FirestoreDocumentSnapshot> getDocument(String path);

  /// Reads multiple documents by their [paths].
  Future<List<FirestoreDocumentSnapshot>> getAllDocuments(List<String> paths) async {
    final List<FirestoreDocumentSnapshot> results = <FirestoreDocumentSnapshot>[];
    for (final String path in paths) {
      results.add(await getDocument(path));
    }
    return results;
  }

  /// Writes [data] to the document at [path], replacing any existing document.
  Future<void> setDocument(String path, Map<String, Object?> data);

  /// Updates [data] fields on an existing document at [path].
  ///
  /// Throws a [StateError] if the document does not exist.
  Future<void> updateDocument(String path, Map<String, Object?> data);

  /// Deletes the document at [path] if it exists.
  Future<void> deleteDocument(String path);

  /// Queries documents directly inside [collectionPath].
  Future<List<FirestoreDocumentSnapshot>> queryCollection(
    String collectionPath, {
    List<FirestoreFieldFilter> filters = const <FirestoreFieldFilter>[],
    String? orderByField,
    bool descending = false,
    int? limitToLast,
  });

  /// Queries documents across all collections named [collectionId].
  Future<List<FirestoreDocumentSnapshot>> queryCollectionGroup(
    String collectionId, {
    List<FirestoreFieldFilter> filters = const <FirestoreFieldFilter>[],
  });

  /// Executes [action] inside an atomic transaction.
  Future<T> runTransaction<T>(
    Future<T> Function(FirestoreDatabaseClient transactionClient) action,
  );
}

/// Component name used in client-info headers for [FirestoreSessionService].
const String firestoreSessionComponent = 'google-adk-firestore-session';

/// Component name used in client-info headers for [FirestoreMemoryService].
const String firestoreMemoryComponent = 'google-adk-firestore-memory';

/// Builds the ADK user-agent / client-info string for Firestore clients.
String buildFirestoreClientInfoUserAgent(
  String component, {
  Map<String, String>? environment,
}) {
  final Map<String, String> env = environment ?? readSystemEnvironment();
  final bool excludeRuntimeTag =
      (env['FIRESTORE_EMULATOR_HOST'] ?? '').trim().isNotEmpty;
  final List<String> labels = getClientLabels(
    excludeRuntimeTag: excludeRuntimeTag,
    environment: env,
  );
  final String frameworkToken = labels.isNotEmpty
      ? labels.first
      : 'google-adk/$adkVersion';
  return '$frameworkToken $component/$adkVersion';
}

/// Live Firestore REST v1 implementation of [FirestoreDatabaseClient].
class HttpFirestoreDatabaseClient extends FirestoreDatabaseClient {
  /// Creates an [HttpFirestoreDatabaseClient] for [projectId] and [databaseId].
  HttpFirestoreDatabaseClient({
    required this.projectId,
    this.databaseId = '(default)',
    this.accessToken,
    this.userAgent,
    HttpClient Function()? httpClientFactory,
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new;

  /// Google Cloud project ID.
  final String projectId;

  /// Firestore database ID (defaults to `'(default)'`).
  final String databaseId;

  /// Optional OAuth2 access token override (defaults to ADC).
  final String? accessToken;

  /// Optional ADK client-info user-agent token sent in `x-goog-api-client`.
  final String? userAgent;

  final HttpClient Function() _httpClientFactory;

  String get _documentsBase =>
      'https://firestore.googleapis.com/v1/projects/'
      '${Uri.encodeComponent(projectId)}/databases/'
      '${Uri.encodeComponent(databaseId)}/documents';

  Future<String> _resolveToken() async {
    if (accessToken != null && accessToken!.isNotEmpty) {
      return accessToken!;
    }
    return resolveDefaultGoogleAccessToken(
      scopes: const <String>['https://www.googleapis.com/auth/datastore'],
    );
  }

  Future<Map<String, Object?>> _requestJson(
    String method,
    Uri uri, {
    Object? body,
    Set<int> allowStatus = const <int>{},
  }) async {
    final String token = await _resolveToken();
    final HttpClient httpClient = _httpClientFactory();
    try {
      final HttpClientRequest request = await httpClient.openUrl(
        method.toUpperCase(),
        uri,
      );
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (userAgent != null && userAgent!.isNotEmpty) {
        request.headers.set('x-goog-api-client', userAgent!);
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final HttpClientResponse response = await request.close();
      final String text = await utf8.decoder.bind(response).join();
      if (allowStatus.contains(response.statusCode)) {
        return <String, Object?>{'_statusCode': response.statusCode};
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Firestore REST request failed (${response.statusCode}): $text',
          uri: uri,
        );
      }
      if (text.trim().isEmpty) {
        return const <String, Object?>{};
      }
      final Object? decoded = jsonDecode(text);
      if (decoded is Map) {
        return decoded.map((Object? k, Object? v) => MapEntry('$k', v));
      }
      if (decoded is List) {
        return <String, Object?>{'_items': decoded};
      }
      return const <String, Object?>{};
    } finally {
      httpClient.close(force: false);
    }
  }

  static Map<String, Object?> _toFirestoreFields(Map<String, Object?> data) {
    return <String, Object?>{
      for (final MapEntry<String, Object?> entry in data.entries)
        entry.key: _toFirestoreFieldValue(entry.value),
    };
  }

  static Map<String, Object?> _toFirestoreFieldValue(Object? value) {
    if (value == null) {
      return const <String, Object?>{'nullValue': null};
    }
    if (value is bool) {
      return <String, Object?>{'booleanValue': value};
    }
    if (value is int) {
      return <String, Object?>{'integerValue': '$value'};
    }
    if (value is double) {
      return <String, Object?>{'doubleValue': value};
    }
    if (value is String) {
      return <String, Object?>{'stringValue': value};
    }
    if (value is Uint8List) {
      return <String, Object?>{'bytesValue': base64.encode(value)};
    }
    if (value is DateTime) {
      return <String, Object?>{
        'timestampValue': value.toUtc().toIso8601String(),
      };
    }
    if (value is List) {
      return <String, Object?>{
        'arrayValue': <String, Object?>{
          'values': value.map(_toFirestoreFieldValue).toList(),
        },
      };
    }
    if (value is Map) {
      return <String, Object?>{
        'mapValue': <String, Object?>{
          'fields': <String, Object?>{
            for (final MapEntry<Object?, Object?> entry in value.entries)
              '${entry.key}': _toFirestoreFieldValue(entry.value),
          },
        },
      };
    }
    return <String, Object?>{'stringValue': '$value'};
  }

  static Map<String, Object?> _fromFirestoreFields(Map<String, Object?>? fields) {
    if (fields == null || fields.isEmpty) {
      return <String, Object?>{};
    }
    return <String, Object?>{
      for (final MapEntry<String, Object?> entry in fields.entries)
        entry.key: _fromFirestoreFieldValue(entry.value),
    };
  }

  static Object? _fromFirestoreFieldValue(Object? raw) {
    if (raw is! Map) {
      return raw;
    }
    if (raw.containsKey('nullValue')) {
      return null;
    }
    if (raw.containsKey('booleanValue')) {
      return raw['booleanValue'] == true;
    }
    if (raw.containsKey('integerValue')) {
      return int.tryParse('${raw['integerValue']}') ?? 0;
    }
    if (raw.containsKey('doubleValue')) {
      return (raw['doubleValue'] as num).toDouble();
    }
    if (raw.containsKey('stringValue')) {
      return raw['stringValue'] as String;
    }
    if (raw.containsKey('bytesValue')) {
      return base64.decode('${raw['bytesValue']}');
    }
    if (raw.containsKey('timestampValue')) {
      return DateTime.tryParse('${raw['timestampValue']}')?.toUtc() ??
          raw['timestampValue'];
    }
    if (raw.containsKey('arrayValue')) {
      final Object? arr = raw['arrayValue'];
      if (arr is Map && arr['values'] is List) {
        return (arr['values'] as List)
            .map(_fromFirestoreFieldValue)
            .toList();
      }
      return <Object?>[];
    }
    if (raw.containsKey('mapValue')) {
      final Object? m = raw['mapValue'];
      if (m is Map && m['fields'] is Map) {
        final Map fields = m['fields'] as Map;
        return <String, Object?>{
          for (final MapEntry<Object?, Object?> entry in fields.entries)
            '${entry.key}': _fromFirestoreFieldValue(entry.value),
        };
      }
      return <String, Object?>{};
    }
    return raw;
  }

  FirestoreDocumentSnapshot _snapshotFromDoc(
    String path,
    Map<String, Object?> doc,
  ) {
    if (doc['_statusCode'] == 404 || doc.isEmpty) {
      return FirestoreDocumentSnapshot(path: path);
    }
    final String fullName = (doc['name'] as String?) ?? path;
    final String docPath = fullName.contains('/documents/')
        ? fullName.split('/documents/').last
        : path;
    final Object? rawFields = doc['fields'];
    final Map<String, Object?> decoded = rawFields is Map
        ? _fromFirestoreFields(
            rawFields.map((Object? k, Object? v) => MapEntry('$k', v)),
          )
        : <String, Object?>{};
    return FirestoreDocumentSnapshot(
      path: docPath,
      data: decoded,
    );
  }

  @override
  Future<FirestoreDocumentSnapshot> getDocument(String path) async {
    final Uri uri = Uri.parse('$_documentsBase/$path');
    final Map<String, Object?> doc = await _requestJson(
      'GET',
      uri,
      allowStatus: const <int>{404},
    );
    return _snapshotFromDoc(path, doc);
  }

  @override
  Future<void> setDocument(String path, Map<String, Object?> data) async {
    final Uri uri = Uri.parse('$_documentsBase/$path');
    await _requestJson(
      'PATCH',
      uri,
      body: <String, Object?>{'fields': _toFirestoreFields(data)},
    );
  }

  @override
  Future<void> updateDocument(String path, Map<String, Object?> data) async {
    final Uri uri = Uri.parse('$_documentsBase/$path').replace(
      queryParameters: <String, String>{
        'currentDocument.exists': 'true',
      },
    );
    await _requestJson(
      'PATCH',
      uri,
      body: <String, Object?>{'fields': _toFirestoreFields(data)},
    );
  }

  @override
  Future<void> deleteDocument(String path) async {
    final Uri uri = Uri.parse('$_documentsBase/$path');
    await _requestJson('DELETE', uri, allowStatus: const <int>{404});
  }

  static Map<String, Object?>? _toFirestoreWhereClause(
    List<FirestoreFieldFilter> filters,
  ) {
    if (filters.isEmpty) {
      return null;
    }
    Map<String, Object?> encodeFilter(FirestoreFieldFilter filter) {
      final String op = switch (filter.operator) {
        FirestoreFilterOperator.equal => 'EQUAL',
        FirestoreFilterOperator.greaterThanOrEqual => 'GREATER_THAN_OR_EQUAL',
        FirestoreFilterOperator.arrayContains => 'ARRAY_CONTAINS',
        FirestoreFilterOperator.arrayContainsAny => 'ARRAY_CONTAINS_ANY',
      };
      return <String, Object?>{
        'fieldFilter': <String, Object?>{
          'field': <String, Object?>{'fieldPath': filter.field},
          'op': op,
          'value': _toFirestoreFieldValue(filter.value),
        },
      };
    }

    if (filters.length == 1) {
      return encodeFilter(filters.first);
    }
    return <String, Object?>{
      'compositeFilter': <String, Object?>{
        'op': 'AND',
        'filters': filters.map(encodeFilter).toList(),
      },
    };
  }

  @override
  Future<List<FirestoreDocumentSnapshot>> queryCollection(
    String collectionPath, {
    List<FirestoreFieldFilter> filters = const <FirestoreFieldFilter>[],
    String? orderByField,
    bool descending = false,
    int? limitToLast,
  }) async {
    final List<String> parts = collectionPath.split('/');
    final String collectionId = parts.last;
    final String parent = parts.length > 1
        ? '$_documentsBase/${parts.sublist(0, parts.length - 1).join('/')}'
        : _documentsBase;
    final Uri uri = Uri.parse('$parent:runQuery');
    final Map<String, Object?>? whereClause = _toFirestoreWhereClause(filters);
    final Map<String, Object?> structuredQuery = <String, Object?>{
      'from': <Map<String, Object?>>[
        <String, Object?>{'collectionId': collectionId},
      ],
      'where': ?whereClause,
      if (orderByField != null && orderByField.isNotEmpty)
        'orderBy': <Map<String, Object?>>[
          <String, Object?>{
            'field': <String, Object?>{'fieldPath': orderByField},
            'direction': descending ? 'DESCENDING' : 'ASCENDING',
          },
        ],
      'limit': ?limitToLast,
    };
    final Map<String, Object?> resp = await _requestJson(
      'POST',
      uri,
      body: <String, Object?>{'structuredQuery': structuredQuery},
    );
    final List<Object?> items = (resp['_items'] as List<Object?>?) ?? <Object?>[];
    final List<FirestoreDocumentSnapshot> results = <FirestoreDocumentSnapshot>[];
    for (final Object? item in items) {
      if (item is! Map || item['document'] is! Map) {
        continue;
      }
      final Map<String, Object?> doc = (item['document'] as Map).map(
        (Object? k, Object? v) => MapEntry('$k', v),
      );
      final FirestoreDocumentSnapshot snap = _snapshotFromDoc(
        collectionPath,
        doc,
      );
      results.add(snap);
    }
    return results;
  }

  @override
  Future<List<FirestoreDocumentSnapshot>> queryCollectionGroup(
    String collectionId, {
    List<FirestoreFieldFilter> filters = const <FirestoreFieldFilter>[],
  }) async {
    final Uri uri = Uri.parse('$_documentsBase:runQuery');
    final Map<String, Object?>? whereClause = _toFirestoreWhereClause(filters);
    final Map<String, Object?> resp = await _requestJson(
      'POST',
      uri,
      body: <String, Object?>{
        'structuredQuery': <String, Object?>{
          'from': <Map<String, Object?>>[
            <String, Object?>{
              'collectionId': collectionId,
              'allDescendants': true,
            },
          ],
          'where': ?whereClause,
        },
      },
    );
    final List<Object?> items = (resp['_items'] as List<Object?>?) ?? <Object?>[];
    final List<FirestoreDocumentSnapshot> results = <FirestoreDocumentSnapshot>[];
    for (final Object? item in items) {
      if (item is! Map || item['document'] is! Map) {
        continue;
      }
      final Map<String, Object?> doc = (item['document'] as Map).map(
        (Object? k, Object? v) => MapEntry('$k', v),
      );
      results.add(_snapshotFromDoc(collectionId, doc));
    }
    return results;
  }

  @override
  Future<T> runTransaction<T>(
    Future<T> Function(FirestoreDatabaseClient transactionClient) action,
  ) {
    return action(this);
  }
}

/// In-memory implementation of [FirestoreDatabaseClient].
class InMemoryFirestoreDatabaseClient extends FirestoreDatabaseClient {
  /// Creates an empty in-memory Firestore client.
  InMemoryFirestoreDatabaseClient();

  final Map<String, Map<String, Object?>> _documents =
      <String, Map<String, Object?>>{};
  Future<void> _txLock = Future<void>.value();

  static String _normalizePath(String path) {
    final List<String> segments = path
        .split('/')
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) {
      throw ArgumentError.value(path, 'path', 'Firestore path must not be empty.');
    }
    return segments.join('/');
  }

  @override
  Future<FirestoreDocumentSnapshot> getDocument(String path) async {
    final String normalized = _normalizePath(path);
    final Map<String, Object?>? stored = _documents[normalized];
    return FirestoreDocumentSnapshot(path: normalized, data: stored);
  }

  @override
  Future<void> setDocument(String path, Map<String, Object?> data) async {
    _rejectDirectlyNestedLists(data);
    final String normalized = _normalizePath(path);
    _documents[normalized] = _deepCopyMap(data);
  }

  @override
  Future<void> updateDocument(String path, Map<String, Object?> data) async {
    _rejectDirectlyNestedLists(data);
    final String normalized = _normalizePath(path);
    final Map<String, Object?>? existing = _documents[normalized];
    if (existing == null) {
      throw StateError('Document at $normalized does not exist.');
    }
    final Map<String, Object?> updated = _deepCopyMap(existing);
    updated.addAll(_deepCopyMap(data));
    _documents[normalized] = updated;
  }

  @override
  Future<void> deleteDocument(String path) async {
    final String normalized = _normalizePath(path);
    _documents.remove(normalized);
  }

  @override
  Future<List<FirestoreDocumentSnapshot>> queryCollection(
    String collectionPath, {
    List<FirestoreFieldFilter> filters = const <FirestoreFieldFilter>[],
    String? orderByField,
    bool descending = false,
    int? limitToLast,
  }) async {
    final String normalizedCollection = _normalizePath(collectionPath);
    final List<String> collectionSegments = normalizedCollection.split('/');
    final int expectedDocSegments = collectionSegments.length + 1;
    final String prefix = '$normalizedCollection/';

    List<FirestoreDocumentSnapshot> matches = <FirestoreDocumentSnapshot>[];
    for (final MapEntry<String, Map<String, Object?>> entry
        in _documents.entries) {
      if (!entry.key.startsWith(prefix)) {
        continue;
      }
      final List<String> docSegments = entry.key.split('/');
      if (docSegments.length != expectedDocSegments) {
        continue;
      }
      final Map<String, Object?> data = entry.value;
      final bool passesFilters = filters.every(
        (FirestoreFieldFilter filter) => filter.matches(data),
      );
      if (passesFilters) {
        matches.add(FirestoreDocumentSnapshot(path: entry.key, data: data));
      }
    }

    if (orderByField != null && orderByField.isNotEmpty) {
      matches.sort((FirestoreDocumentSnapshot a, FirestoreDocumentSnapshot b) {
        final Object? va = a.toMap()?[orderByField];
        final Object? vb = b.toMap()?[orderByField];
        final int cmp = _compareFirestoreValues(va, vb);
        return descending ? -cmp : cmp;
      });
    }

    if (limitToLast != null) {
      if (limitToLast <= 0) {
        matches = <FirestoreDocumentSnapshot>[];
      } else if (matches.length > limitToLast) {
        matches = matches.sublist(matches.length - limitToLast);
      }
    }

    return matches;
  }

  @override
  Future<List<FirestoreDocumentSnapshot>> queryCollectionGroup(
    String collectionId, {
    List<FirestoreFieldFilter> filters = const <FirestoreFieldFilter>[],
  }) async {
    final String trimmedId = collectionId.trim();
    if (trimmedId.isEmpty) {
      throw ArgumentError.value(
        collectionId,
        'collectionId',
        'Collection ID must not be empty.',
      );
    }

    final List<FirestoreDocumentSnapshot> matches =
        <FirestoreDocumentSnapshot>[];
    for (final MapEntry<String, Map<String, Object?>> entry
        in _documents.entries) {
      final List<String> segments = entry.key.split('/');
      if (segments.length < 2) {
        continue;
      }
      final String parentCollection = segments[segments.length - 2];
      if (parentCollection != trimmedId) {
        continue;
      }
      final Map<String, Object?> data = entry.value;
      final bool passesFilters = filters.every(
        (FirestoreFieldFilter filter) => filter.matches(data),
      );
      if (passesFilters) {
        matches.add(FirestoreDocumentSnapshot(path: entry.key, data: data));
      }
    }
    return matches;
  }

  @override
  Future<T> runTransaction<T>(
    Future<T> Function(FirestoreDatabaseClient transactionClient) action,
  ) async {
    final Completer<void> next = Completer<void>();
    final Future<void> previous = _txLock;
    _txLock = next.future;
    try {
      await previous;
      final Map<String, Map<String, Object?>> backup = <String, Map<String, Object?>>{
        for (final MapEntry<String, Map<String, Object?>> entry
            in _documents.entries)
          entry.key: _deepCopyMap(entry.value),
      };
      try {
        return await action(this);
      } catch (_) {
        _documents
          ..clear()
          ..addAll(backup);
        rethrow;
      }
    } finally {
      next.complete();
    }
  }
}

/// Session service backed by Google Cloud Firestore.
///
/// Stores sessions under `<rootCollection>/<appName>/users/<userId>/sessions/<sessionId>`
/// with events in an `events` subcollection, while sharing `app_states` and
/// `user_states` collections across sessions.
///
/// ```dart
/// final service = FirestoreSessionService();
/// final session = await service.createSession(
///   appName: 'my_app',
///   userId: 'user_1',
///   state: {'app:region': 'us', 'user:theme': 'dark', 'step': 1},
/// );
/// ```
class FirestoreSessionService extends BaseSessionService {
  /// Creates a Firestore session service.
  ///
  /// If [client] is omitted, an [InMemoryFirestoreDatabaseClient] is used.
  /// [rootCollection] defaults to `ADK_FIRESTORE_ROOT_COLLECTION` from the
  /// environment or [defaultFirestoreRootCollection].
  FirestoreSessionService({
    FirestoreDatabaseClient? client,
    String? project,
    String? database,
    String? rootCollection,
    this.sessionsCollection = defaultFirestoreSessionsCollection,
    this.eventsCollection = defaultFirestoreEventsCollection,
    this.appStateCollection = defaultFirestoreAppStateCollection,
    this.userStateCollection = defaultFirestoreUserStateCollection,
  }) : client =
           client ??
           (project != null && project.trim().isNotEmpty
               ? HttpFirestoreDatabaseClient(
                   projectId: project.trim(),
                   databaseId: (database != null && database.trim().isNotEmpty)
                       ? database.trim()
                       : '(default)',
                   userAgent: buildFirestoreClientInfoUserAgent(
                     firestoreSessionComponent,
                   ),
                 )
               : InMemoryFirestoreDatabaseClient()),
       rootCollection =
           rootCollection ??
           _nonEmptyEnv('ADK_FIRESTORE_ROOT_COLLECTION') ??
           defaultFirestoreRootCollection;

  /// Underlying Firestore database client.
  final FirestoreDatabaseClient client;

  /// Root collection name for session hierarchies.
  final String rootCollection;

  /// Subcollection name for sessions under each user document.
  final String sessionsCollection;

  /// Subcollection name for events under each session document.
  final String eventsCollection;

  /// Collection name for application-scoped states.
  final String appStateCollection;

  /// Collection name for user-scoped states.
  final String userStateCollection;

  final Map<(String, String, String), Future<void>> _sessionLocks =
      <(String, String, String), Future<void>>{};

  static void _validateIdentityComponent(String name, String value) {
    if (value.isEmpty) {
      throw ArgumentError.value(
        value,
        name,
        '$name must be a non-empty string.',
      );
    }
    if (value.contains('/')) {
      throw ArgumentError.value(
        value,
        name,
        '$name must not contain "/": $value',
      );
    }
    if (value == '.' || value == '..') {
      throw ArgumentError.value(
        value,
        name,
        '$name must not be "." or "..": $value',
      );
    }
    if (value.length >= 4 &&
        value.startsWith('__') &&
        value.endsWith('__')) {
      throw ArgumentError.value(
        value,
        name,
        '$name is reserved by Firestore (__.*__): $value',
      );
    }
  }

  String _sessionsCollectionPath(String appName, String userId) {
    _validateIdentityComponent('app_name', appName);
    _validateIdentityComponent('user_id', userId);
    return '$rootCollection/$appName/users/$userId/$sessionsCollection';
  }

  String _sessionDocPath(String appName, String userId, String sessionId) {
    _validateIdentityComponent('session_id', sessionId);
    return '${_sessionsCollectionPath(appName, userId)}/$sessionId';
  }

  String _eventsCollectionPath(
    String appName,
    String userId,
    String sessionId,
  ) => '${_sessionDocPath(appName, userId, sessionId)}/$eventsCollection';

  String _appStateDocPath(String appName) => '$appStateCollection/$appName';

  String _userStateDocPath(String appName, String userId) =>
      '$userStateCollection/$appName/users/$userId';

  Future<T> _withSessionLock<T>({
    required String appName,
    required String userId,
    required String sessionId,
    required Future<T> Function() action,
  }) async {
    final (String, String, String) key = (appName, userId, sessionId);
    final Completer<void> completer = Completer<void>();
    final Future<void> previous = _sessionLocks[key] ?? Future<void>.value();
    final Future<void> current = previous.whenComplete(() => completer.future);
    _sessionLocks[key] = current;
    try {
      await previous;
      return await action();
    } finally {
      completer.complete();
      if (identical(_sessionLocks[key], current)) {
        _sessionLocks.remove(key);
      }
    }
  }

  static Map<String, Object?> _mergeState({
    Map<String, Object?>? appState,
    Map<String, Object?>? userState,
    required Map<String, Object?> sessionState,
  }) {
    final Map<String, Object?> merged = _deepCopyMap(sessionState);
    if (appState != null) {
      appState.forEach((String key, Object? value) {
        merged['${State.appPrefix}$key'] = value;
      });
    }
    if (userState != null) {
      userState.forEach((String key, Object? value) {
        merged['${State.userPrefix}$key'] = value;
      });
    }
    return merged;
  }

  @override
  Future<Session> createSession({
    required String appName,
    required String userId,
    Map<String, Object?>? state,
    String? sessionId,
  }) async {
    final String resolvedSessionId = sessionId ?? newAdkId(prefix: 'session_');

    final Map<String, Object?> initialState = state ?? <String, Object?>{};
    final SessionStateDelta deltas = extractStateDelta(initialState);
    final Map<String, Object?> appStateDelta = deltas.app;
    final Map<String, Object?> userStateDelta = deltas.user;
    final Map<String, Object?> sessionState = _makeJsonSafeMap(deltas.session);

    final String sessionPath = _sessionDocPath(
      appName,
      userId,
      resolvedSessionId,
    );
    final String appPath = _appStateDocPath(appName);
    final String userPath = _userStateDocPath(appName, userId);
    final double now = getTime();

    final Map<String, Object?> sessionData = <String, Object?>{
      'id': resolvedSessionId,
      'appName': appName,
      'userId': userId,
      'state': jsonEncode(sessionState),
      'createTime': now,
      'updateTime': now,
      'revision': 0,
    };

    final (
      Map<String, Object?> storageAppState,
      Map<String, Object?> storageUserState,
    ) = await client.runTransaction<(Map<String, Object?>, Map<String, Object?>)>((
      FirestoreDatabaseClient txn,
    ) async {
      final FirestoreDocumentSnapshot snap = await txn.getDocument(sessionPath);
      if (snap.exists) {
        throw AlreadyExistsError('Session $resolvedSessionId already exists.');
      }

      final FirestoreDocumentSnapshot appSnap = await txn.getDocument(appPath);
      final FirestoreDocumentSnapshot userSnap = await txn.getDocument(userPath);

      Map<String, Object?> currentApp = appSnap.exists
          ? _decodeFirestoreMap(appSnap.toMap())
          : <String, Object?>{};
      Map<String, Object?> currentUser = userSnap.exists
          ? _decodeFirestoreMap(userSnap.toMap())
          : <String, Object?>{};

      if (appStateDelta.isNotEmpty) {
        currentApp.addAll(appStateDelta);
        final Map<String, Object?> encodedApp = _encodeFirestoreMap(currentApp);
        await txn.setDocument(appPath, encodedApp);
        currentApp = _decodeFirestoreMap(encodedApp);
      }
      if (userStateDelta.isNotEmpty) {
        currentUser.addAll(userStateDelta);
        final Map<String, Object?> encodedUser = _encodeFirestoreMap(
          currentUser,
        );
        await txn.setDocument(userPath, encodedUser);
        currentUser = _decodeFirestoreMap(encodedUser);
      }

      await txn.setDocument(sessionPath, sessionData);
      return (currentApp, currentUser);
    });

    final Map<String, Object?> mergedState = _mergeState(
      appState: storageAppState,
      userState: storageUserState,
      sessionState: sessionState,
    );

    return Session(
      id: resolvedSessionId,
      appName: appName,
      userId: userId,
      state: mergedState,
      events: <Event>[],
      lastUpdateTime: now,
      storageUpdateMarker: '0',
    );
  }

  @override
  Future<Session?> getSession({
    required String appName,
    required String userId,
    required String sessionId,
    GetSessionConfig? config,
  }) async {
    final String sessionPath = _sessionDocPath(appName, userId, sessionId);
    final FirestoreDocumentSnapshot doc = await client.getDocument(sessionPath);
    if (!doc.exists) {
      return null;
    }
    final Map<String, Object?>? data = doc.toMap();
    if (data == null || data.isEmpty) {
      return null;
    }

    final String appPath = _appStateDocPath(appName);
    final String userPath = _userStateDocPath(appName, userId);

    List<FirestoreDocumentSnapshot> eventDocs;
    FirestoreDocumentSnapshot appDoc;
    FirestoreDocumentSnapshot userDoc;

    if (config != null && config.numRecentEvents == 0) {
      eventDocs = const <FirestoreDocumentSnapshot>[];
      final List<FirestoreDocumentSnapshot> stateDocs = await Future.wait(
        <Future<FirestoreDocumentSnapshot>>[
          client.getDocument(appPath),
          client.getDocument(userPath),
        ],
      );
      appDoc = stateDocs[0];
      userDoc = stateDocs[1];
    } else {
      final List<FirestoreFieldFilter> filters = <FirestoreFieldFilter>[];
      if (config?.afterTimestamp != null) {
        filters.add(
          FirestoreFieldFilter(
            field: 'timestamp',
            operator: FirestoreFilterOperator.greaterThanOrEqual,
            value: config!.afterTimestamp,
          ),
        );
      }

      final Future<List<FirestoreDocumentSnapshot>> eventsFuture = client
          .queryCollection(
            _eventsCollectionPath(appName, userId, sessionId),
            filters: filters,
            orderByField: 'timestamp',
            limitToLast: config?.numRecentEvents,
          );
      final Future<FirestoreDocumentSnapshot> appFuture = client.getDocument(
        appPath,
      );
      final Future<FirestoreDocumentSnapshot> userFuture = client.getDocument(
        userPath,
      );

      eventDocs = await eventsFuture;
      appDoc = await appFuture;
      userDoc = await userFuture;
    }

    final List<Event> events = <Event>[];
    for (final FirestoreDocumentSnapshot eventDoc in eventDocs) {
      final Map<String, Object?>? eventData = eventDoc.toMap();
      if (eventData != null && eventData.containsKey('event_data')) {
        final Object? ed = eventData['event_data'];
        if (ed is String) {
          final Object? decoded = jsonDecode(ed);
          if (decoded is Map) {
            events.add(_firestoreEventFromJson(_castStringObjectMap(decoded)));
          }
        } else if (ed is Map) {
          events.add(_firestoreEventFromJson(_castStringObjectMap(ed)));
        }
      }
    }

    final Map<String, Object?> sessionState = _decodeSessionState(data['state']);
    final Map<String, Object?> appState = appDoc.exists
        ? _decodeFirestoreMap(appDoc.toMap())
        : <String, Object?>{};
    final Map<String, Object?> userState = userDoc.exists
        ? _decodeFirestoreMap(userDoc.toMap())
        : <String, Object?>{};

    final Map<String, Object?> mergedState = _mergeState(
      appState: appState,
      userState: userState,
      sessionState: sessionState,
    );

    final int currentRevision = _asInt(data['revision']) ?? 0;
    return Session(
      id: sessionId,
      appName: appName,
      userId: userId,
      state: mergedState,
      events: events,
      lastUpdateTime: _toEpochSeconds(data['updateTime']) ?? 0.0,
      storageUpdateMarker: '$currentRevision',
    );
  }

  @override
  Future<ListSessionsResponse> listSessions({
    required String appName,
    String? userId,
  }) async {
    _validateIdentityComponent('app_name', appName);
    if (userId == '') {
      return ListSessionsResponse(sessions: <Session>[]);
    }
    final List<FirestoreDocumentSnapshot> docs;
    if (userId != null) {
      docs = await client.queryCollection(
        _sessionsCollectionPath(appName, userId),
        filters: <FirestoreFieldFilter>[
          FirestoreFieldFilter(
            field: 'appName',
            operator: FirestoreFilterOperator.equal,
            value: appName,
          ),
        ],
      );
    } else {
      docs = await client.queryCollectionGroup(
        sessionsCollection,
        filters: <FirestoreFieldFilter>[
          FirestoreFieldFilter(
            field: 'appName',
            operator: FirestoreFilterOperator.equal,
            value: appName,
          ),
        ],
      );
    }

    final List<Map<String, Object?>> sessionDataList = docs
        .map((FirestoreDocumentSnapshot doc) => doc.toMap())
        .whereType<Map<String, Object?>>()
        .where((Map<String, Object?> data) => data.isNotEmpty)
        .toList(growable: false);

    final FirestoreDocumentSnapshot appDoc = await client.getDocument(
      _appStateDocPath(appName),
    );
    final Map<String, Object?> appState = appDoc.exists
        ? _decodeFirestoreMap(appDoc.toMap())
        : <String, Object?>{};

    final Map<String, Map<String, Object?>> userStatesMap =
        <String, Map<String, Object?>>{};
    if (userId != null && userId.isNotEmpty) {
      final FirestoreDocumentSnapshot userDoc = await client.getDocument(
        _userStateDocPath(appName, userId),
      );
      if (userDoc.exists) {
        userStatesMap[userId] = _decodeFirestoreMap(userDoc.toMap());
      }
    } else {
      final List<String> uniqueUserIds =
          sessionDataList
              .map((Map<String, Object?> s) => s['userId'])
              .whereType<String>()
              .toSet()
              .toList()
            ..sort();
      if (uniqueUserIds.isNotEmpty) {
        final List<String> userPaths = uniqueUserIds
            .map((String uid) => _userStateDocPath(appName, uid))
            .toList(growable: false);
        final List<FirestoreDocumentSnapshot> userDocs = await client
            .getAllDocuments(userPaths);
        for (final FirestoreDocumentSnapshot uDoc in userDocs) {
          if (uDoc.exists) {
            userStatesMap[uDoc.id] = _decodeFirestoreMap(uDoc.toMap());
          }
        }
      }
    }

    final List<Session> sessions = <Session>[];
    for (final Map<String, Object?> data in sessionDataList) {
      final String uId = '${data['userId'] ?? ''}';
      final Map<String, Object?> sState = _decodeSessionState(data['state']);
      final Map<String, Object?> uState =
          userStatesMap[uId] ?? <String, Object?>{};
      final Map<String, Object?> merged = _mergeState(
        appState: appState,
        userState: uState,
        sessionState: sState,
      );

      sessions.add(
        Session(
          id: '${data['id'] ?? ''}',
          appName: '${data['appName'] ?? appName}',
          userId: uId,
          state: merged,
          events: <Event>[],
          lastUpdateTime: _toEpochSeconds(data['updateTime']) ?? 0.0,
        ),
      );
    }

    sessions.sort((Session a, Session b) {
      final int timeCmp = a.lastUpdateTime.compareTo(b.lastUpdateTime);
      if (timeCmp != 0) {
        return timeCmp;
      }
      final int userCmp = a.userId.compareTo(b.userId);
      if (userCmp != 0) {
        return userCmp;
      }
      return a.id.compareTo(b.id);
    });

    return ListSessionsResponse(sessions: sessions);
  }

  @override
  Future<Map<String, Object?>> getUserState({
    required String appName,
    required String userId,
  }) async {
    _validateIdentityComponent('app_name', appName);
    _validateIdentityComponent('user_id', userId);
    final FirestoreDocumentSnapshot userDoc = await client.getDocument(
      _userStateDocPath(appName, userId),
    );
    if (!userDoc.exists) {
      return <String, Object?>{};
    }
    return _decodeFirestoreMap(userDoc.toMap());
  }

  @override
  Future<void> deleteSession({
    required String appName,
    required String userId,
    required String sessionId,
  }) async {
    final String sessionPath = _sessionDocPath(appName, userId, sessionId);
    try {
      await client.runTransaction<void>((FirestoreDatabaseClient txn) async {
        final FirestoreDocumentSnapshot snap = await txn.getDocument(
          sessionPath,
        );
        if (snap.exists) {
          await txn.updateDocument(sessionPath, <String, Object?>{
            'status': 'DELETING',
          });
        }
      });
    } catch (_) {
      // Best-effort status marker update before deleting event documents.
    }

    final List<FirestoreDocumentSnapshot> eventDocs = await client
        .queryCollection(_eventsCollectionPath(appName, userId, sessionId));
    for (final FirestoreDocumentSnapshot eventDoc in eventDocs) {
      await client.deleteDocument(eventDoc.path);
    }
    await client.deleteDocument(sessionPath);
  }

  @override
  Future<Event> appendEvent({
    required Session session,
    required Event event,
  }) async {
    if (event.partial == true) {
      return event;
    }

    // Apply temp: keys to live session state, then strip temp: keys from persistence.
    if (event.actions.stateDelta.isNotEmpty) {
      event.actions.stateDelta.forEach((String key, Object? value) {
        if (key.startsWith(State.tempPrefix)) {
          session.state[key] = value;
        }
      });
    }
    final Event trimmedEvent = eventForPersistence(event);

    final String sessionPath = _sessionDocPath(
      session.appName,
      session.userId,
      session.id,
    );
    final SessionStateDelta stateDeltas = extractStateDelta(
      trimmedEvent.actions.stateDelta,
    );
    final Map<String, Object?> appUpdates = stateDeltas.app;
    final Map<String, Object?> userUpdates = stateDeltas.user;
    final Map<String, Object?> sessionUpdates = stateDeltas.session;

    final String appPath = _appStateDocPath(session.appName);
    final String userPath = _userStateDocPath(session.appName, session.userId);

    await _withSessionLock<void>(
      appName: session.appName,
      userId: session.userId,
      sessionId: session.id,
      action: () async {
        final int newRevisionCount = await client.runTransaction<int>((
          FirestoreDatabaseClient txn,
        ) async {
          final FirestoreDocumentSnapshot sessionSnap = await txn.getDocument(
            sessionPath,
          );
          if (!sessionSnap.exists) {
            throw SessionNotFoundError('Session ${session.id} not found.');
          }

          final Map<String, Object?> sessionDoc =
              sessionSnap.toMap() ?? <String, Object?>{};
          if (sessionDoc['status'] == 'DELETING') {
            throw StateError(
              'Session ${session.id} is currently being deleted.',
            );
          }

          final int currentRevision = _asInt(sessionDoc['revision']) ?? 0;
          if (session.storageUpdateMarker != null &&
              session.storageUpdateMarker != '$currentRevision') {
            throw StaleSessionError(_staleSessionErrorMessage);
          }

          final FirestoreDocumentSnapshot? appSnap = appUpdates.isNotEmpty
              ? await txn.getDocument(appPath)
              : null;
          final FirestoreDocumentSnapshot? userSnap = userUpdates.isNotEmpty
              ? await txn.getDocument(userPath)
              : null;

          if (appUpdates.isNotEmpty && appSnap != null) {
            final Map<String, Object?> currentApp = appSnap.exists
                ? _decodeFirestoreMap(appSnap.toMap())
                : <String, Object?>{};
            currentApp.addAll(appUpdates);
            await txn.setDocument(appPath, _encodeFirestoreMap(currentApp));
          }

          if (userUpdates.isNotEmpty && userSnap != null) {
            final Map<String, Object?> currentUser = userSnap.exists
                ? _decodeFirestoreMap(userSnap.toMap())
                : <String, Object?>{};
            currentUser.addAll(userUpdates);
            await txn.setDocument(userPath, _encodeFirestoreMap(currentUser));
          }

          final int nextRevision = currentRevision + 1;
          final Map<String, Object?> sessionOnlyState = <String, Object?>{
            for (final MapEntry<String, Object?> entry in session.state.entries)
              if (!entry.key.startsWith(State.appPrefix) &&
                  !entry.key.startsWith(State.userPrefix) &&
                  !entry.key.startsWith(State.tempPrefix))
                entry.key: entry.value,
          };
          sessionOnlyState.addAll(sessionUpdates);
          final Map<String, Object?> safeSessionState = _makeJsonSafeMap(
            sessionOnlyState,
          );

          await txn.updateDocument(sessionPath, <String, Object?>{
            'state': jsonEncode(safeSessionState),
            'updateTime': trimmedEvent.timestamp,
            'revision': nextRevision,
          });

          final String eventPath =
              '${_eventsCollectionPath(session.appName, session.userId, session.id)}/${trimmedEvent.id}';
          await txn.setDocument(eventPath, <String, Object?>{
            'event_data': jsonEncode(
              makeJsonSafeValue(_firestoreEventToJson(trimmedEvent)),
            ),
            'timestamp': trimmedEvent.timestamp,
            'appName': session.appName,
            'userId': session.userId,
          });

          return nextRevision;
        });

        session.storageUpdateMarker = '$newRevisionCount';
        session.lastUpdateTime = trimmedEvent.timestamp;
      },
    );

    return commitEventToSession(session: session, event: trimmedEvent);
  }
}

/// Memory service backed by Google Cloud Firestore.
///
/// Indexes session events and memories with extracted keywords into a top-level
/// Firestore collection and supports keyword-based memory search.
///
/// ```dart
/// final memoryService = FirestoreMemoryService();
/// await memoryService.addSessionToMemory(session);
/// final results = await memoryService.searchMemory(
///   appName: 'my_app',
///   userId: 'user_1',
///   query: 'flight booking confirmation',
/// );
/// ```
class FirestoreMemoryService extends BaseMemoryService {
  /// Creates a Firestore memory service.
  FirestoreMemoryService({
    FirestoreDatabaseClient? client,
    String? project,
    String? database,
    String? eventsCollection,
    Set<String>? stopWords,
    String? memoriesCollection,
  }) : client =
           client ??
           (project != null && project.trim().isNotEmpty
               ? HttpFirestoreDatabaseClient(
                   projectId: project.trim(),
                   databaseId: (database != null && database.trim().isNotEmpty)
                       ? database.trim()
                       : '(default)',
                   userAgent: buildFirestoreClientInfoUserAgent(
                     firestoreMemoryComponent,
                   ),
                 )
               : InMemoryFirestoreDatabaseClient()),
       eventsCollection =
           (eventsCollection == null || eventsCollection.trim().isEmpty)
           ? defaultFirestoreEventsCollection
           : eventsCollection,
       memoriesCollection =
           (memoriesCollection == null || memoriesCollection.trim().isEmpty)
           ? defaultFirestoreMemoriesCollection
           : memoriesCollection,
       stopWords = stopWords ?? englishStopWords;

  /// Underlying Firestore database client.
  final FirestoreDatabaseClient client;

  /// Name of the events collection or collection group.
  final String eventsCollection;

  /// Name of the top-level memories collection.
  final String memoriesCollection;

  /// Words ignored when extracting search keywords.
  final Set<String> stopWords;

  static String _memoryDocId({
    required String appName,
    required String userId,
    required String? sessionId,
    required String eventId,
  }) {
    final String key = <String>[
      appName,
      userId,
      sessionId ?? '',
      eventId,
    ].join('\x00');
    return sha256.convert(utf8.encode(key)).toString();
  }

  @override
  Future<void> addSessionToMemory(
    Session session, {
    Map<String, Object?>? customMetadata,
  }) async {
    final List<Event> activeEvents = applyRewinds(session.events);
    final Set<String> activeIds = activeEvents
        .map((Event e) => e.id)
        .where((String id) => id.isNotEmpty)
        .toSet();
    for (final Event event in session.events) {
      if (event.id.isEmpty || activeIds.contains(event.id)) {
        continue;
      }
      final String docId = _memoryDocId(
        appName: session.appName,
        userId: session.userId,
        sessionId: session.id,
        eventId: event.id,
      );
      await client.deleteDocument('$memoriesCollection/$docId');
    }
    await _writeMemories(
      appName: session.appName,
      userId: session.userId,
      sessionId: session.id,
      events: activeEvents,
    );
  }

  @override
  Future<void> addEventsToMemory({
    required String appName,
    required String userId,
    required List<Event> events,
    String? sessionId,
    Map<String, Object?>? customMetadata,
  }) async {
    await _writeMemories(
      appName: appName,
      userId: userId,
      sessionId: sessionId,
      events: events,
    );
  }

  @override
  Future<void> addMemory({
    required String appName,
    required String userId,
    required List<MemoryEntry> memories,
    Map<String, Object?>? customMetadata,
  }) async {
    for (final MemoryEntry memory in memories) {
      final Content content = memory.content;
      if (content.parts.isEmpty) {
        continue;
      }
      final List<Part> nonThoughtParts = content.parts
          .where((Part part) => !part.thought)
          .toList(growable: false);
      if (nonThoughtParts.isEmpty) {
        continue;
      }
      final String text = nonThoughtParts
          .where((Part part) => part.text != null && part.text!.isNotEmpty)
          .map((Part part) => part.text!)
          .join(' ');
      if (text.isEmpty) {
        continue;
      }
      final Set<String> keywords = extractKeywords(text, stopWords: stopWords);
      if (keywords.isEmpty) {
        continue;
      }
      final Content storedContent = Content(
        role: content.role,
        parts: nonThoughtParts,
      );
      final String entryId = (memory.id != null && memory.id!.isNotEmpty)
          ? memory.id!
          : 'mem_${sha256.convert(utf8.encode('${memory.author ?? ''}:${memory.timestamp ?? ''}:$text')).toString().substring(0, 32)}';
      final String docId = _memoryDocId(
        appName: appName,
        userId: userId,
        sessionId: null,
        eventId: entryId,
      );
      final double timestamp = _parseMemoryTimestamp(memory.timestamp);
      await client.setDocument('$memoriesCollection/$docId', <String, Object?>{
        'appName': appName,
        'userId': userId,
        'sessionId': null,
        'keywords': keywords.toList(growable: false),
        'author': memory.author ?? '',
        'content': _firestoreContentToJson(storedContent),
        'timestamp': timestamp,
      });
    }
  }

  Future<void> _writeMemories({
    required String appName,
    required String userId,
    required String? sessionId,
    required List<Event> events,
  }) async {
    final Set<String> seenEventIds = <String>{};
    for (final Event event in events) {
      if (!seenEventIds.add(event.id)) {
        continue;
      }
      final Content? content = event.content;
      if (content == null || content.parts.isEmpty) {
        continue;
      }
      final List<Part> nonThoughtParts = content.parts
          .where((Part part) => !part.thought)
          .toList(growable: false);
      if (nonThoughtParts.isEmpty) {
        continue;
      }
      final String text = nonThoughtParts
          .where((Part part) => part.text != null && part.text!.isNotEmpty)
          .map((Part part) => part.text!)
          .join(' ');
      if (text.isEmpty) {
        continue;
      }
      final Set<String> keywords = extractKeywords(text, stopWords: stopWords);
      if (keywords.isEmpty) {
        continue;
      }
      final Content storedContent = Content(
        role: content.role,
        parts: nonThoughtParts,
      );
      final String docId = _memoryDocId(
        appName: appName,
        userId: userId,
        sessionId: sessionId,
        eventId: event.id,
      );
      await client.setDocument('$memoriesCollection/$docId', <String, Object?>{
        'appName': appName,
        'userId': userId,
        'sessionId': sessionId,
        'keywords': keywords.toList(growable: false),
        'author': event.author,
        'content': _firestoreContentToJson(storedContent),
        'timestamp': event.timestamp,
      });
    }
  }

  List<String> _extractQueryKeywords(String text) {
    final List<String> keywords = <String>[];
    final Set<String> seen = <String>{};
    for (final RegExpMatch match in RegExp(r'[A-Za-z]+').allMatches(text)) {
      if (match.end - match.start > _maxQueryKeywordLength) {
        continue;
      }
      final String word = match.group(0)!.toLowerCase();
      if (stopWords.contains(word) || !seen.add(word)) {
        continue;
      }
      keywords.add(word);
      if (keywords.length == _maxQueryKeywords) {
        break;
      }
    }
    return keywords;
  }

  @override
  Future<SearchMemoryResponse> searchMemory({
    required String appName,
    required String userId,
    required String query,
  }) async {
    final List<String> keywords = _extractQueryKeywords(query);
    if (keywords.isEmpty) {
      return SearchMemoryResponse();
    }

    final List<FirestoreDocumentSnapshot> docs = await client.queryCollection(
      memoriesCollection,
      filters: <FirestoreFieldFilter>[
        FirestoreFieldFilter(
          field: 'appName',
          operator: FirestoreFilterOperator.equal,
          value: appName,
        ),
        FirestoreFieldFilter(
          field: 'userId',
          operator: FirestoreFilterOperator.equal,
          value: userId,
        ),
        FirestoreFieldFilter(
          field: 'keywords',
          operator: FirestoreFilterOperator.arrayContainsAny,
          value: keywords,
        ),
      ],
    );
    if (docs.isEmpty) {
      return SearchMemoryResponse();
    }

    final Set<(String?, String, String?)> seen = <(String?, String, String?)>{};
    final List<MemoryEntry> memories = <MemoryEntry>[];
    for (final FirestoreDocumentSnapshot doc in docs) {
      final Map<String, Object?>? data = doc.toMap();
      if (data == null || data['content'] is! Map) {
        continue;
      }
      final MemoryEntry entry;
      try {
        final Content decodedContent = _firestoreContentFromJson(
          _castStringObjectMap(data['content']),
        );
        final List<Part> visibleParts = decodedContent.parts
            .where((Part part) => !part.thought)
            .toList(growable: false);
        if (visibleParts.isEmpty) {
          continue;
        }
        final Content content = Content(
          role: decodedContent.role,
          parts: visibleParts,
        );
        final double ts = _toEpochSeconds(data['timestamp']) ?? 0.0;
        entry = MemoryEntry(
          content: content,
          author: '${data['author'] ?? ''}',
          timestamp: formatTimestamp(ts),
        );
      } catch (error, stackTrace) {
        developer.log(
          'Skipping malformed Firestore memory entry.',
          name: 'adk_dart.integrations.firestore',
          level: 900,
          error: error,
          stackTrace: stackTrace,
        );
        continue;
      }

      final String contentText = entry.content.parts
          .where((Part p) => p.text != null && p.text!.isNotEmpty)
          .map((Part p) => p.text!)
          .join(' ');
      final (String?, String, String?) key = (
        entry.author,
        contentText,
        entry.timestamp,
      );
      if (seen.add(key)) {
        memories.add(entry);
      }
    }

    return SearchMemoryResponse(memories: memories);
  }
}

String? _nonEmptyEnv(String name) {
  final String? value = Platform.environment[name]?.trim();
  return (value == null || value.isEmpty) ? null : value;
}

double? _toEpochSeconds(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is num) {
    return value.toDouble();
  }
  if (value is DateTime) {
    return value.toUtc().microsecondsSinceEpoch /
        Duration.microsecondsPerSecond;
  }
  if (value is String) {
    final double? parsed = double.tryParse(value);
    if (parsed != null) {
      return parsed;
    }
    final DateTime? dt = DateTime.tryParse(value);
    if (dt != null) {
      return dt.toUtc().microsecondsSinceEpoch /
          Duration.microsecondsPerSecond;
    }
  }
  return null;
}

double _parseMemoryTimestamp(String? timestamp) {
  if (timestamp == null || timestamp.isEmpty) {
    return 0.0;
  }
  return _toEpochSeconds(timestamp) ?? 0.0;
}

int _compareFirestoreValues(Object? a, Object? b) {
  final double? na = _toEpochSeconds(a);
  final double? nb = _toEpochSeconds(b);
  if (na != null && nb != null) {
    return na.compareTo(nb);
  }
  if (a is Comparable && b is Comparable) {
    try {
      return a.compareTo(b);
    } catch (_) {
      return '$a'.compareTo('$b');
    }
  }
  return '$a'.compareTo('$b');
}

int? _asInt(Object? value) {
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

Map<String, Object?> _decodeSessionState(Object? rawState) {
  if (rawState is Map) {
    return _castStringObjectMap(rawState);
  }
  if (rawState is String && rawState.trim().isNotEmpty) {
    try {
      final Object? decoded = jsonDecode(rawState);
      if (decoded is Map) {
        return _castStringObjectMap(decoded);
      }
    } catch (_) {
      return <String, Object?>{};
    }
  }
  return <String, Object?>{};
}

Map<String, Object?> _makeJsonSafeMap(Map<String, Object?> state) {
  return makeJsonSafeState(state);
}

Map<String, Object?> _deepCopyMap(Map<String, Object?> source) {
  return <String, Object?>{
    for (final MapEntry<String, Object?> entry in source.entries)
      entry.key: _deepCopyValue(entry.value),
  };
}

Object? _deepCopyValue(Object? value) {
  if (value is Uint8List) {
    return Uint8List.fromList(value);
  }
  if (value is Map) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': _deepCopyValue(entry.value),
    };
  }
  if (value is List) {
    return value.map(_deepCopyValue).toList();
  }
  return value;
}

Map<String, Object?> _castStringObjectMap(Object? value) {
  if (value is Map) {
    return value.map((Object? k, Object? v) => MapEntry('$k', v));
  }
  return <String, Object?>{};
}

Map<String, Object?> _firestoreEventToJson(Event event) {
  return <String, Object?>{
    'invocationId': event.invocationId,
    'author': event.author,
    'id': event.id,
    'timestamp': event.timestamp,
    'actions': _firestoreEventActionsToJson(event.actions),
    if (!event.nodeInfo.isEmpty)
      'nodeInfo': eventNodeInfoToJson(event.nodeInfo),
    if (event.hasOutput) 'output': event.output,
    if (event.longRunningToolIds != null)
      'longRunningToolIds': event.longRunningToolIds!.toList(),
    if (event.branch != null) 'branch': event.branch,
    if (event.isolationScope != null) 'isolationScope': event.isolationScope,
    if (event.modelVersion != null) 'modelVersion': event.modelVersion,
    if (event.content != null)
      'content': _firestoreContentToJson(event.content!),
    if (event.partial != null) 'partial': event.partial,
    if (event.turnComplete != null) 'turnComplete': event.turnComplete,
    if (event.finishReason != null) 'finishReason': event.finishReason,
    if (event.errorCode != null) 'errorCode': event.errorCode,
    if (event.errorMessage != null) 'errorMessage': event.errorMessage,
    if (event.interrupted != null) 'interrupted': event.interrupted,
    if (event.customMetadata != null) 'customMetadata': event.customMetadata,
    if (event.usageMetadata != null) 'usageMetadata': event.usageMetadata,
    if (event.inputTranscription != null)
      'inputTranscription': event.inputTranscription,
    if (event.outputTranscription != null)
      'outputTranscription': event.outputTranscription,
    if (event.avgLogprobs != null) 'avgLogprobs': event.avgLogprobs,
    if (event.logprobsResult != null) 'logprobsResult': event.logprobsResult,
    if (event.cacheMetadata != null) 'cacheMetadata': event.cacheMetadata,
    if (event.citationMetadata != null)
      'citationMetadata': event.citationMetadata,
    if (event.groundingMetadata != null)
      'groundingMetadata': event.groundingMetadata,
    if (event.urlContextMetadata != null)
      'urlContextMetadata': event.urlContextMetadata,
    if (event.interactionId != null) 'interactionId': event.interactionId,
    if (event.environmentId != null) 'environmentId': event.environmentId,
    if (event.liveSessionId != null) 'liveSessionId': event.liveSessionId,
    if (event.liveSessionResumptionUpdate != null)
      'liveSessionResumptionUpdate': event.liveSessionResumptionUpdate,
    if (event.goAway != null) 'goAway': event.goAway,
    if (event.cacheCreationTokenCount != null)
      'cacheCreationTokenCount': event.cacheCreationTokenCount,
    if (event.turnCompleteReason != null)
      'turnCompleteReason': event.turnCompleteReason,
    if (event.interactionStatus != null)
      'interactionStatus': event.interactionStatus,
    if (event.voiceActivity != null)
      'voiceActivity': event.voiceActivity!.toJson(),
    if (event.customFields.isNotEmpty) 'customFields': event.customFields,
  };
}

Event _firestoreEventFromJson(Map<String, Object?> json) {
  final Object? rawVoiceActivity =
      json['voiceActivity'] ?? json['voice_activity'];
  final Event event = Event(
    invocationId: '${json['invocationId'] ?? json['invocation_id'] ?? ''}',
    author: '${json['author'] ?? ''}',
    id: '${json['id'] ?? ''}',
    timestamp: _toEpochSeconds(json['timestamp']) ?? 0.0,
    actions: _firestoreEventActionsFromJson(
      _castStringObjectMap(json['actions']),
    ),
    nodeInfo: eventNodeInfoFromJson(
      _castStringObjectMap(json['nodeInfo'] ?? json['node_info']),
    ),
    longRunningToolIds: (json['longRunningToolIds'] is List)
        ? (json['longRunningToolIds'] as List).whereType<String>().toSet()
        : null,
    branch: json['branch'] as String?,
    isolationScope:
        (json['isolationScope'] ?? json['isolation_scope']) as String?,
    modelVersion: (json['modelVersion'] ?? json['model_version']) as String?,
    content: json['content'] is Map
        ? _firestoreContentFromJson(_castStringObjectMap(json['content']))
        : null,
    partial: json['partial'] as bool?,
    turnComplete: (json['turnComplete'] ?? json['turn_complete']) as bool?,
    finishReason: (json['finishReason'] ?? json['finish_reason']) as String?,
    errorCode: (json['errorCode'] ?? json['error_code']) as String?,
    errorMessage: (json['errorMessage'] ?? json['error_message']) as String?,
    interrupted: json['interrupted'] as bool?,
    customMetadata: json['customMetadata'] is Map
        ? (json['customMetadata'] as Map).map(
            (Object? k, Object? v) => MapEntry('$k', v),
          )
        : null,
    usageMetadata: json['usageMetadata'],
    inputTranscription: json['inputTranscription'],
    outputTranscription: json['outputTranscription'],
    avgLogprobs: (json['avgLogprobs'] is num)
        ? (json['avgLogprobs'] as num).toDouble()
        : null,
    logprobsResult: json['logprobsResult'],
    cacheMetadata: json['cacheMetadata'],
    citationMetadata: json['citationMetadata'],
    groundingMetadata: json['groundingMetadata'],
    urlContextMetadata:
        json['urlContextMetadata'] ?? json['url_context_metadata'],
    interactionId: json['interactionId'] as String?,
    environmentId: json['environmentId'] as String?,
    liveSessionId: json['liveSessionId'] as String?,
    liveSessionResumptionUpdate: json['liveSessionResumptionUpdate'],
    goAway: json['goAway'],
    cacheCreationTokenCount: _asInt(
      json['cacheCreationTokenCount'] ?? json['cache_creation_token_count'],
    ),
    turnCompleteReason:
        (json['turnCompleteReason'] ?? json['turn_complete_reason']) as String?,
    interactionStatus:
        (json['interactionStatus'] ?? json['interaction_status']) as String?,
    voiceActivity: rawVoiceActivity is Map
        ? VoiceActivity.fromJson(_castStringObjectMap(rawVoiceActivity))
        : null,
  );
  if (json.containsKey('output')) {
    event.output = json['output'];
    event.hasOutput = true;
  }
  final Object? rawCustomFields =
      json['customFields'] ?? json['custom_fields'];
  if (rawCustomFields is Map) {
    event.customFields.addAll(_castStringObjectMap(rawCustomFields));
  }
  return event;
}

Map<String, Object?> _firestoreEventActionsToJson(EventActions actions) {
  return <String, Object?>{
    if (actions.skipSummarization != null)
      'skipSummarization': actions.skipSummarization,
    'stateDelta': actions.stateDelta,
    'artifactDelta': actions.artifactDelta,
    if (actions.transferToAgent != null)
      'transferToAgent': actions.transferToAgent,
    if (actions.escalate != null) 'escalate': actions.escalate,
    if (actions.requestedAuthConfigs.isNotEmpty)
      'requestedAuthConfigs': actions.requestedAuthConfigs,
    if (actions.requestedToolConfirmations.isNotEmpty)
      'requestedToolConfirmations': actions.requestedToolConfirmations,
    if (actions.renderUiWidgets.isNotEmpty)
      'renderUiWidgets': actions.renderUiWidgets
          .map((UiWidget widget) => widget.toJson())
          .toList(growable: false),
    if (actions.compaction != null)
      'compaction': <String, Object?>{
        'startTimestamp': actions.compaction!.startTimestamp,
        'endTimestamp': actions.compaction!.endTimestamp,
        'compactedContent': _firestoreContentToJson(
          actions.compaction!.compactedContent,
        ),
      },
    if (actions.endOfAgent != null) 'endOfAgent': actions.endOfAgent,
    if (actions.agentState != null) 'agentState': actions.agentState,
    if (actions.rewindBeforeInvocationId != null)
      'rewindBeforeInvocationId': actions.rewindBeforeInvocationId,
    if (actions.route != null) 'route': actions.route,
  };
}

EventActions _firestoreEventActionsFromJson(Map<String, Object?> json) {
  EventCompaction? compaction;
  if (json['compaction'] is Map) {
    final Map<String, Object?> compactionMap = _castStringObjectMap(
      json['compaction'],
    );
    compaction = EventCompaction(
      startTimestamp: _toEpochSeconds(compactionMap['startTimestamp']) ?? 0.0,
      endTimestamp: _toEpochSeconds(compactionMap['endTimestamp']) ?? 0.0,
      compactedContent: _firestoreContentFromJson(
        _castStringObjectMap(compactionMap['compactedContent']),
      ),
    );
  }
  final Map<String, int> artifactDelta = <String, int>{};
  final Object? rawArtifactDelta =
      json['artifactDelta'] ?? json['artifact_delta'];
  if (rawArtifactDelta is Map) {
    rawArtifactDelta.forEach((Object? k, Object? v) {
      if (v is num) {
        artifactDelta['$k'] = v.toInt();
      }
    });
  }
  final Map<String, Object> requestedAuthConfigs = <String, Object>{};
  if (json['requestedAuthConfigs'] is Map) {
    (json['requestedAuthConfigs'] as Map).forEach((Object? k, Object? v) {
      if (v != null) {
        requestedAuthConfigs['$k'] = v;
      }
    });
  }
  final Map<String, Object> requestedToolConfirmations = <String, Object>{};
  if (json['requestedToolConfirmations'] is Map) {
    (json['requestedToolConfirmations'] as Map).forEach((Object? k, Object? v) {
      if (v != null) {
        requestedToolConfirmations['$k'] = v;
      }
    });
  }
  final List<UiWidget> widgets = <UiWidget>[];
  if (json['renderUiWidgets'] is List) {
    for (final Object? item in json['renderUiWidgets'] as List) {
      if (item is Map) {
        widgets.add(UiWidget.fromJson(_castStringObjectMap(item)));
      }
    }
  }
  return EventActions(
    skipSummarization:
        (json['skipSummarization'] ?? json['skip_summarization']) as bool?,
    stateDelta: _castStringObjectMap(json['stateDelta'] ?? json['state_delta']),
    artifactDelta: artifactDelta,
    transferToAgent:
        (json['transferToAgent'] ?? json['transfer_to_agent']) as String?,
    escalate: json['escalate'] as bool?,
    requestedAuthConfigs: requestedAuthConfigs,
    requestedToolConfirmations: requestedToolConfirmations,
    renderUiWidgets: widgets,
    compaction: compaction,
    endOfAgent: (json['endOfAgent'] ?? json['end_of_agent']) as bool?,
    agentState: json['agentState'] is Map
        ? _castStringObjectMap(json['agentState'])
        : null,
    rewindBeforeInvocationId:
        (json['rewindBeforeInvocationId'] ?? json['rewind_before_invocation_id'])
            as String?,
    route: json['route'],
  );
}

Map<String, Object?> _firestoreContentToJson(Content content) {
  return <String, Object?>{
    if (content.role != null) 'role': content.role,
    'parts': content.parts.map(_firestorePartToJson).toList(),
  };
}

Content _firestoreContentFromJson(Map<String, Object?> json) {
  final List<Part> parts = <Part>[];
  if (json['parts'] is List) {
    for (final Object? item in json['parts'] as List) {
      if (item is Map) {
        parts.add(_firestorePartFromJson(_castStringObjectMap(item)));
      }
    }
  }
  return Content(role: json['role'] as String?, parts: parts);
}

Map<String, Object?> _firestorePartToJson(Part part) {
  return <String, Object?>{
    if (part.text != null) 'text': part.text,
    'thought': part.thought,
    if (part.thoughtSignature != null)
      'thoughtSignature': List<int>.from(part.thoughtSignature!),
    if (part.functionCall != null)
      'functionCall': <String, Object?>{
        'name': part.functionCall!.name,
        'args': part.functionCall!.args,
        if (part.functionCall!.id != null) 'id': part.functionCall!.id,
        if (part.functionCall!.partialArgs != null)
          'partialArgs': part.functionCall!.partialArgs,
        if (part.functionCall!.willContinue != null)
          'willContinue': part.functionCall!.willContinue,
      },
    if (part.functionResponse != null)
      'functionResponse': <String, Object?>{
        'name': part.functionResponse!.name,
        'response': part.functionResponse!.response,
        if (part.functionResponse!.id != null) 'id': part.functionResponse!.id,
      },
    if (part.inlineData != null)
      'inlineData': <String, Object?>{
        'mimeType': part.inlineData!.mimeType,
        'data': part.inlineData!.data,
        if (part.inlineData!.displayName != null)
          'displayName': part.inlineData!.displayName,
      },
    if (part.fileData != null)
      'fileData': <String, Object?>{
        'fileUri': part.fileData!.fileUri,
        if (part.fileData!.mimeType != null)
          'mimeType': part.fileData!.mimeType,
        if (part.fileData!.displayName != null)
          'displayName': part.fileData!.displayName,
      },
    if (part.executableCode != null) 'executableCode': part.executableCode,
    if (part.codeExecutionResult != null)
      'codeExecutionResult': part.codeExecutionResult,
  };
}

Part _firestorePartFromJson(Map<String, Object?> json) {
  FunctionCall? functionCall;
  final Object? rawFc = json['functionCall'] ?? json['function_call'];
  if (rawFc is Map) {
    final Map<String, Object?> fcMap = _castStringObjectMap(rawFc);
    final Object? rawPartialArgs =
        fcMap['partialArgs'] ?? fcMap['partial_args'];
    final List<Map<String, Object?>>? partialArgs = rawPartialArgs is List
        ? rawPartialArgs
              .whereType<Map>()
              .map((Map item) => _castStringObjectMap(item))
              .toList()
        : null;
    functionCall = FunctionCall(
      name: '${fcMap['name'] ?? ''}',
      args: fcMap['args'] is Map
          ? (fcMap['args'] as Map).map(
              (Object? k, Object? v) => MapEntry('$k', v),
            )
          : <String, dynamic>{},
      id: fcMap['id'] as String?,
      partialArgs: partialArgs,
      willContinue:
          (fcMap['willContinue'] ?? fcMap['will_continue']) as bool?,
    );
  }

  FunctionResponse? functionResponse;
  final Object? rawFr = json['functionResponse'] ?? json['function_response'];
  if (rawFr is Map) {
    final Map<String, Object?> frMap = _castStringObjectMap(rawFr);
    functionResponse = FunctionResponse(
      name: '${frMap['name'] ?? ''}',
      response: frMap['response'] is Map
          ? (frMap['response'] as Map).map(
              (Object? k, Object? v) => MapEntry('$k', v),
            )
          : <String, dynamic>{},
      id: frMap['id'] as String?,
    );
  }

  InlineData? inlineData;
  final Object? rawInline = json['inlineData'] ?? json['inline_data'];
  if (rawInline is Map) {
    final Map<String, Object?> inlineMap = _castStringObjectMap(rawInline);
    final List<int> bytes = <int>[];
    if (inlineMap['data'] is List) {
      for (final Object? item in inlineMap['data'] as List) {
        if (item is num) {
          bytes.add(item.toInt());
        }
      }
    }
    inlineData = InlineData(
      mimeType: '${inlineMap['mimeType'] ?? inlineMap['mime_type'] ?? ''}',
      data: bytes,
      displayName:
          (inlineMap['displayName'] ?? inlineMap['display_name']) as String?,
    );
  }

  FileData? fileData;
  final Object? rawFile = json['fileData'] ?? json['file_data'];
  if (rawFile is Map) {
    final Map<String, Object?> fileMap = _castStringObjectMap(rawFile);
    fileData = FileData(
      fileUri: '${fileMap['fileUri'] ?? fileMap['file_uri'] ?? ''}',
      mimeType: (fileMap['mimeType'] ?? fileMap['mime_type']) as String?,
      displayName:
          (fileMap['displayName'] ?? fileMap['display_name']) as String?,
    );
  }

  List<int>? thoughtSignature;
  final Object? rawSig = json['thoughtSignature'] ?? json['thought_signature'];
  if (rawSig is List) {
    thoughtSignature = rawSig
        .whereType<num>()
        .map((num n) => n.toInt())
        .toList();
  }

  return Part(
    text: json['text'] as String?,
    thought: (json['thought'] as bool?) ?? false,
    thoughtSignature: thoughtSignature,
    functionCall: functionCall,
    functionResponse: functionResponse,
    inlineData: inlineData,
    fileData: fileData,
    executableCode: json['executableCode'] ?? json['executable_code'],
    codeExecutionResult:
        json['codeExecutionResult'] ?? json['code_execution_result'],
  );
}
