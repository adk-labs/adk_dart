/// Toolset and tools for interacting with environments.
library;

export 'environment_toolset_stub.dart'
    if (dart.library.io) 'environment_toolset_io.dart';
