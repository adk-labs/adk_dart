/// Real MongoDB driver implementation backed by `package:mongo_dart`.
library;

import 'dart:async';

import 'package:mongo_dart/mongo_dart.dart' as mongo;

import 'mongodb_session_service.dart'
    show
        MongoDbDuplicateKeyException,
        MongoDbOperationFailure,
        MongoDbSessionClient,
        MongoDbSessionCollection,
        MongoDbSessionDatabase,
        MongoDbUpdateResult,
        resolveMongoDbUriForDatabase;

/// Default factory creating a lazy [MongoDartSessionClient].
MongoDbSessionClient createDefaultMongoDbSessionClient(
  String dbUrl, {
  Map<String, Object?>? mongoClientKwargs,
}) {
  return MongoDartSessionClient(
    dbUrl: dbUrl,
    mongoClientKwargs: mongoClientKwargs,
  );
}

/// Returns whether TLS should be enabled for [uri] and optional [kwargs].
bool _shouldUseTls(String uri, Map<String, Object?>? kwargs) {
  if (uri.startsWith('mongodb+srv://')) {
    return true;
  }
  final int qIdx = uri.indexOf('?');
  if (qIdx >= 0) {
    final String query = uri.substring(qIdx + 1);
    for (final String part in query.split('&')) {
      final int eqIdx = part.indexOf('=');
      if (eqIdx <= 0) {
        continue;
      }
      final String key = Uri.decodeQueryComponent(
        part.substring(0, eqIdx),
      ).toLowerCase();
      final String value = Uri.decodeQueryComponent(
        part.substring(eqIdx + 1),
      ).toLowerCase();
      if ((key == 'tls' || key == 'ssl') && value == 'true') {
        return true;
      }
      if (key == 'tlsallowinvalidcertificates' && value == 'true') {
        return true;
      }
      if ((key == 'tlscafile' || key == 'tlscertificatekeyfile') &&
          value.isNotEmpty) {
        return true;
      }
    }
  }
  if (kwargs != null) {
    for (final MapEntry<String, Object?> entry in kwargs.entries) {
      final String key = entry.key.toLowerCase();
      final Object? value = entry.value;
      if ((key == 'tls' || key == 'ssl' || key == 'tlsallowinvalidcertificates') &&
          (value == true || value?.toString().toLowerCase() == 'true')) {
        return true;
      }
      if ((key == 'tlscafile' || key == 'tlscertificatekeyfile') &&
          value != null &&
          value.toString().isNotEmpty) {
        return true;
      }
    }
  }
  return false;
}

/// Real [MongoDbSessionClient] backed by `package:mongo_dart`.
///
/// Connections are opened lazily per database on first operation, matching
/// PyMongo's lazy connect behavior.
class MongoDartSessionClient implements MongoDbSessionClient {
  /// Creates a lazy MongoDB client targeting [dbUrl].
  MongoDartSessionClient({
    required this.dbUrl,
    Map<String, Object?>? mongoClientKwargs,
  }) : mongoClientKwargs = mongoClientKwargs == null
           ? null
           : Map<String, Object?>.from(mongoClientKwargs) {
    final String trimmed = dbUrl.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        dbUrl,
        'dbUrl',
        '`dbUrl` must be a non-empty string.',
      );
    }
    if (!trimmed.startsWith('mongodb://') &&
        !trimmed.startsWith('mongodb+srv://')) {
      throw ArgumentError.value(
        dbUrl,
        'dbUrl',
        'Invalid MongoDB URI scheme; expected `mongodb://` or `mongodb+srv://`.',
      );
    }
  }

  /// Original MongoDB connection URI.
  final String dbUrl;

  /// Optional MongoDB client options forwarded via URI query parameters.
  final Map<String, Object?>? mongoClientKwargs;

  final Map<String, MongoDartSessionDatabase> _databases =
      <String, MongoDartSessionDatabase>{};
  bool _isClosed = false;

  /// Whether [close] has been called on this client.
  bool get isClosed => _isClosed;

  @override
  MongoDbSessionDatabase database(String databaseName) {
    if (_isClosed) {
      throw StateError('MongoDartSessionClient has been closed.');
    }
    return _databases.putIfAbsent(databaseName, () {
      final String resolvedUri = resolveMongoDbUriForDatabase(
        dbUrl.trim(),
        databaseName,
        mongoClientKwargs: mongoClientKwargs,
      );
      final bool useTls = _shouldUseTls(resolvedUri, mongoClientKwargs);
      return MongoDartSessionDatabase(
        name: databaseName,
        uri: resolvedUri,
        useTls: useTls,
        mongoClientKwargs: mongoClientKwargs,
      );
    });
  }

  @override
  Future<void> close() async {
    _isClosed = true;
    final List<MongoDartSessionDatabase> dbs = _databases.values.toList();
    _databases.clear();
    for (final MongoDartSessionDatabase db in dbs) {
      await db.close();
    }
  }
}

/// Real [MongoDbSessionDatabase] backed by `package:mongo_dart`'s [mongo.Db].
class MongoDartSessionDatabase implements MongoDbSessionDatabase {
  /// Creates a lazy database handle for [name] at [uri].
  MongoDartSessionDatabase({
    required this.name,
    required this.uri,
    required this.useTls,
    this.mongoClientKwargs,
  });

  @override
  final String name;

  /// Resolved connection URI pointing to [name].
  final String uri;

  /// Whether to open the connection with TLS enabled.
  final bool useTls;

  /// Optional client kwargs passed from [MongoDartSessionClient].
  final Map<String, Object?>? mongoClientKwargs;

  mongo.Db? _db;
  Future<mongo.Db>? _openFuture;
  bool _isClosed = false;

  final Map<String, MongoDartSessionCollection> _collections =
      <String, MongoDartSessionCollection>{};

  Future<mongo.Db> _ensureOpen() async {
    if (_isClosed) {
      throw StateError('MongoDartSessionDatabase($name) has been closed.');
    }
    final mongo.Db? existing = _db;
    if (existing != null && existing.isConnected) {
      return existing;
    }
    final Future<mongo.Db>? pending = _openFuture;
    if (pending != null) {
      return pending;
    }
    final Future<mongo.Db> opening = _openNewConnection();
    _openFuture = opening;
    try {
      final mongo.Db opened = await opening;
      _db = opened;
      return opened;
    } catch (_) {
      _openFuture = null;
      _db = null;
      rethrow;
    } finally {
      if (identical(_openFuture, opening)) {
        _openFuture = null;
      }
    }
  }

  Future<mongo.Db> _openNewConnection() async {
    final mongo.Db? previous = _db;
    if (previous != null) {
      try {
        await previous.close();
      } catch (_) {}
    }
    final mongo.Db db = await mongo.Db.create(uri);
    final bool allowInvalidCerts =
        mongoClientKwargs?['tlsAllowInvalidCertificates'] == true ||
        mongoClientKwargs?['tlsAllowInvalidCertificates']
                ?.toString()
                .toLowerCase() ==
            'true';
    final String? tlsCAFile = mongoClientKwargs?['tlsCAFile']?.toString();
    final String? tlsCertKeyFile =
        mongoClientKwargs?['tlsCertificateKeyFile']?.toString();
    final String? tlsCertKeyPassword =
        mongoClientKwargs?['tlsCertificateKeyFilePassword']?.toString();
    await db.open(
      secure: useTls,
      tlsAllowInvalidCertificates: allowInvalidCerts,
      tlsCAFile: tlsCAFile,
      tlsCertificateKeyFile: tlsCertKeyFile,
      tlsCertificateKeyFilePassword: tlsCertKeyPassword,
    );
    return db;
  }

  @override
  MongoDbSessionCollection collection(String collectionName) {
    return _collections.putIfAbsent(
      collectionName,
      () => MongoDartSessionCollection(database: this, name: collectionName),
    );
  }

  /// Lists collection names in this database, optionally matching [filter].
  Future<List<String>> listCollectionNames({
    Map<String, Object?>? filter,
  }) async {
    final mongo.Db db = await _ensureOpen();
    final Map<String, dynamic> bsonFilter = _toBsonMap(filter);
    try {
      if (db.masterConnection.serverCapabilities.supportsOpMsg) {
        final List<Map<String, dynamic>> infos = await db
            .modernListCollections(filter: bsonFilter)
            .toList();
        return infos
            .map((Map<String, dynamic> info) => info['name'])
            .whereType<String>()
            .toList(growable: false);
      }
      final List<String?> names = await db.getCollectionNames(bsonFilter);
      return names.whereType<String>().toList(growable: false);
    } catch (error) {
      throw _mapMongoError(error);
    }
  }

  /// Explicitly creates a collection named [collectionName].
  Future<void> createCollection(
    String collectionName, {
    bool checkExists = false,
  }) async {
    if (checkExists) {
      final List<String> existing = await listCollectionNames(
        filter: <String, Object?>{'name': collectionName},
      );
      if (existing.contains(collectionName)) {
        return;
      }
    }
    final mongo.Db db = await _ensureOpen();
    try {
      final Map<String, dynamic> result = await db.createCollection(
        collectionName,
      );
      _throwIfCommandFailed(result);
    } catch (error) {
      throw _mapMongoError(error);
    }
  }

  /// Closes the underlying [mongo.Db] connection if open.
  Future<void> close() async {
    _isClosed = true;
    final mongo.Db? existing = _db;
    _db = null;
    _openFuture = null;
    if (existing != null) {
      try {
        await existing.close();
      } catch (_) {}
    }
  }
}

/// Real [MongoDbSessionCollection] backed by `package:mongo_dart`.
class MongoDartSessionCollection implements MongoDbSessionCollection {
  /// Creates a collection handle bound to [database] and [name].
  MongoDartSessionCollection({required this.database, required this.name});

  /// Owning database handle.
  final MongoDartSessionDatabase database;

  @override
  final String name;

  Future<(mongo.Db, mongo.DbCollection)> _openCollection() async {
    final mongo.Db db = await database._ensureOpen();
    return (db, db.collection(name));
  }

  @override
  Future<String> createIndex(
    List<(String, int)> keys, {
    String? name,
    int? expireAfterSeconds,
  }) async {
    final Map<String, int> keyMap = <String, int>{
      for (final (String field, int dir) in keys) field: dir,
    };
    final String resolvedName =
        name ??
        keys.map(((String, int) e) => '${e.$1}_${e.$2}').join('_');
    final Map<String, Object> indexSpec = <String, Object>{
      'key': keyMap,
      'name': resolvedName,
      'expireAfterSeconds': ?expireAfterSeconds,
    };
    final (mongo.Db db, mongo.DbCollection _) = await _openCollection();
    try {
      final Map<String, dynamic> result = await db.runCommand(
        <String, Object>{
          'createIndexes': this.name,
          'indexes': <Map<String, Object>>[indexSpec],
        },
      );
      _throwIfCommandFailed(result);
      return resolvedName;
    } catch (error) {
      throw _mapMongoError(error);
    }
  }

  @override
  Future<Map<String, Object?>?> findOne(
    Map<String, Object?> filter, {
    Map<String, Object?>? projection,
  }) async {
    final (mongo.Db _, mongo.DbCollection collection) = await _openCollection();
    try {
      final Map<String, dynamic>? doc = await collection.modernFindOne(
        filter: _toBsonMap(filter),
        projection: projection == null ? null : _toProjectionMap(projection),
      );
      return doc == null ? null : _fromBsonMap(doc);
    } catch (error) {
      throw _mapMongoError(error);
    }
  }

  @override
  Future<List<Map<String, Object?>>> find(
    Map<String, Object?> filter, {
    Map<String, Object?>? projection,
    List<(String, int)>? sort,
    int? limit,
  }) async {
    if (limit != null && limit <= 0) {
      return <Map<String, Object?>>[];
    }
    final (mongo.Db _, mongo.DbCollection collection) = await _openCollection();
    final Map<String, Object>? sortMap = sort == null || sort.isEmpty
        ? null
        : <String, Object>{
            for (final (String field, int dir) in sort) field: dir,
          };
    try {
      final List<Map<String, dynamic>> docs = await collection
          .modernFind(
            filter: _toBsonMap(filter),
            projection: projection == null
                ? null
                : _toProjectionMap(projection),
            sort: sortMap,
            limit: limit,
          )
          .toList();
      return docs.map(_fromBsonMap).toList(growable: false);
    } catch (error) {
      throw _mapMongoError(error);
    }
  }

  @override
  Future<void> insertOne(Map<String, Object?> document) async {
    final (mongo.Db _, mongo.DbCollection collection) = await _openCollection();
    try {
      final mongo.WriteResult result = await collection.insertOne(
        _toBsonMap(document),
      );
      _checkWriteResult(result);
    } catch (error) {
      throw _mapMongoError(error);
    }
  }

  @override
  Future<MongoDbUpdateResult> updateOne(
    Map<String, Object?> filter,
    Map<String, Object?> update, {
    bool upsert = false,
  }) async {
    final (mongo.Db _, mongo.DbCollection collection) = await _openCollection();
    try {
      final mongo.WriteResult result = await collection.updateOne(
        _toBsonMap(filter),
        _toBsonMap(update),
        upsert: upsert,
      );
      _checkWriteResult(result);
      Object? upsertedId;
      if (result.serverResponses.isNotEmpty) {
        final Object? rawUpserted = result.serverResponses.first['upserted'];
        if (rawUpserted is List && rawUpserted.isNotEmpty) {
          final Object? first = rawUpserted.first;
          if (first is Map) {
            upsertedId = _fromBsonValue(first['_id']);
          }
        }
      }
      return MongoDbUpdateResult(
        matchedCount: result.nMatched,
        modifiedCount: result.nModified,
        upsertedId: upsertedId,
      );
    } catch (error) {
      throw _mapMongoError(error);
    }
  }

  @override
  Future<int> deleteOne(Map<String, Object?> filter) async {
    final (mongo.Db _, mongo.DbCollection collection) = await _openCollection();
    try {
      final mongo.WriteResult result = await collection.deleteOne(
        _toBsonMap(filter),
      );
      _checkWriteResult(result);
      return result.nRemoved;
    } catch (error) {
      throw _mapMongoError(error);
    }
  }

  @override
  Future<int> deleteMany(Map<String, Object?> filter) async {
    final (mongo.Db _, mongo.DbCollection collection) = await _openCollection();
    try {
      final mongo.WriteResult result = await collection.deleteMany(
        _toBsonMap(filter),
      );
      _checkWriteResult(result);
      return result.nRemoved;
    } catch (error) {
      throw _mapMongoError(error);
    }
  }

  /// Executes an aggregation [pipeline] on this collection.
  Future<List<Map<String, Object?>>> aggregate(
    List<Map<String, Object?>> pipeline, {
    int? maxTimeMs,
  }) async {
    final (mongo.Db _, mongo.DbCollection collection) = await _openCollection();
    final List<Map<String, Object>> bsonPipeline = pipeline
        .map(_toCommandMap)
        .toList(growable: false);
    final mongo.AggregateOptions? options =
        maxTimeMs != null && maxTimeMs >= 1
        ? mongo.AggregateOptions(maxTimeMS: maxTimeMs)
        : null;
    try {
      final List<Map<String, dynamic>> docs = await collection
          .modernAggregate(bsonPipeline, aggregateOptions: options)
          .toList();
      return docs.map(_fromBsonMap).toList(growable: false);
    } catch (error) {
      throw _mapMongoError(error);
    }
  }

  /// Lists Atlas Search / Vector Search indexes on this collection.
  Future<List<Map<String, Object?>>> listSearchIndexes([String? indexName]) {
    final Map<String, Object?> spec = <String, Object?>{
      'name': ?indexName,
    };
    return aggregate(<Map<String, Object?>>[
      <String, Object?>{r'$listSearchIndexes': spec},
    ]);
  }

  /// Creates an Atlas Search / Vector Search index using [model].
  Future<void> createSearchIndex({required Map<String, Object?> model}) async {
    final (mongo.Db db, mongo.DbCollection _) = await _openCollection();
    try {
      final Map<String, dynamic> result = await db.runCommand(
        <String, Object>{
          'createSearchIndexes': name,
          'indexes': <Map<String, Object>>[_toCommandMap(model)],
        },
      );
      _throwIfCommandFailed(result);
    } catch (error) {
      throw _mapMongoError(error);
    }
  }
}

void _checkWriteResult(mongo.WriteResult result) {
  if (result.hasWriteErrors) {
    final int? code = result.writeError?.code;
    final String errmsg =
        result.writeError?.errmsg ?? 'MongoDB write error (code: $code)';
    if (code == 11000 || errmsg.contains('E11000')) {
      throw MongoDbDuplicateKeyException(errmsg);
    }
    throw MongoDbOperationFailure(errmsg, code: code);
  }
  if (result.hasWriteConcernError) {
    final int? code = result.writeConcernError?.code;
    final String errmsg =
        result.writeConcernError?.errmsg ??
        'MongoDB write concern error (code: $code)';
    throw MongoDbOperationFailure(errmsg, code: code);
  }
  if (!result.operationSucceeded) {
    final Map<String, dynamic> raw = result.serverResponses.isNotEmpty
        ? result.serverResponses.first
        : const <String, dynamic>{};
    _throwIfCommandFailed(raw);
    throw const MongoDbOperationFailure('MongoDB write operation failed.');
  }
}

void _throwIfCommandFailed(Map<String, dynamic> result) {
  final Object? ok = result['ok'];
  if (ok == 1.0 || ok == 1 || ok == true) {
    return;
  }
  final int? code = (result['code'] as num?)?.toInt();
  final String? codeName = result['codeName']?.toString();
  final String errmsg =
      result['errmsg']?.toString() ??
      result['err']?.toString() ??
      'MongoDB command failed: $result';
  if (code == 11000 || errmsg.contains('E11000')) {
    throw MongoDbDuplicateKeyException(errmsg);
  }
  throw MongoDbOperationFailure(errmsg, code: code, codeName: codeName);
}

Object _mapMongoError(Object error) {
  if (error is MongoDbDuplicateKeyException ||
      error is MongoDbOperationFailure) {
    return error;
  }
  if (error is Map) {
    final int? code = (error['code'] as num?)?.toInt();
    final String? codeName = error['codeName']?.toString();
    final String errmsg =
        error['errmsg']?.toString() ?? error['err']?.toString() ?? '$error';
    if (code == 11000 || errmsg.contains('E11000')) {
      return MongoDbDuplicateKeyException(errmsg);
    }
    return MongoDbOperationFailure(errmsg, code: code, codeName: codeName);
  }
  if (error is mongo.MongoDartError) {
    final int? code = error.mongoCode;
    final String? codeName = error.errorCodeName;
    if (code == 11000 || error.message.contains('E11000')) {
      return MongoDbDuplicateKeyException(error.message);
    }
    if (code != null || codeName != null) {
      return MongoDbOperationFailure(
        error.message,
        code: code,
        codeName: codeName,
      );
    }
  }
  return error;
}

Map<String, dynamic> _toBsonMap(Map<String, Object?>? map) {
  if (map == null || map.isEmpty) {
    return <String, dynamic>{};
  }
  return map.map(
    (String key, Object? value) => MapEntry(key, _toBsonValue(value)),
  );
}

Map<String, Object> _toProjectionMap(Map<String, Object?> map) {
  final Map<String, Object> out = <String, Object>{};
  map.forEach((String key, Object? value) {
    final Object? converted = _toBsonValue(value);
    if (converted != null) {
      out[key] = converted;
    }
  });
  return out;
}

Map<String, Object> _toCommandMap(Map<String, Object?> map) {
  final Map<String, Object> out = <String, Object>{};
  map.forEach((String key, Object? value) {
    final Object? converted = _toBsonValue(value);
    if (converted != null) {
      out[key] = converted;
    }
  });
  return out;
}

Object? _toBsonValue(Object? value) {
  if (value is Map) {
    final Map<String, dynamic> out = <String, dynamic>{};
    value.forEach((Object? k, Object? v) {
      out['$k'] = _toBsonValue(v);
    });
    return out;
  }
  if (value is List) {
    return value.map(_toBsonValue).toList(growable: false);
  }
  return value;
}

Map<String, Object?> _fromBsonMap(Map<String, dynamic> map) {
  return map.map(
    (String key, dynamic value) => MapEntry(key, _fromBsonValue(value)),
  );
}

Object? _fromBsonValue(Object? value) {
  if (value is mongo.ObjectId) {
    return value.oid;
  }
  if (value is mongo.BsonBinary) {
    return List<int>.from(value.byteList);
  }
  if (value is Map) {
    return value.map(
      (Object? k, Object? v) => MapEntry('$k', _fromBsonValue(v)),
    );
  }
  if (value is List) {
    return value.map(_fromBsonValue).toList();
  }
  return value;
}
