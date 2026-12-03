/// Base environment interface and path resolution helpers.
library;

export 'base_environment_stub.dart'
    if (dart.library.io) 'base_environment_io.dart';
