/// Web / non-IO stub for the default MongoDB session client factory.
library;

import 'mongodb_session_service.dart' show MongoDbSessionClient;

/// Always throws [UnsupportedError] on platforms without `dart:io`.
MongoDbSessionClient createDefaultMongoDbSessionClient(
  String dbUrl, {
  Map<String, Object?>? mongoClientKwargs,
}) {
  throw UnsupportedError(
    'Direct MongoDB connections require dart:io. Inject a custom '
    'MongoDbSessionClient or use InMemoryMongoDbSessionClient on web.',
  );
}
