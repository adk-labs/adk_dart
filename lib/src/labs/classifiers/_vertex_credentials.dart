/// Web-safe conditional loader for Application Default Credentials.
library;

export '_vertex_credentials_stub.dart'
    if (dart.library.io) '_vertex_credentials_io.dart';
