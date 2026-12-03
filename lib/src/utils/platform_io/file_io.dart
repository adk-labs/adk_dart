/// Platform-conditional file, network exception, and mTLS HTTP client helpers.
library;

export 'file_io_stub.dart' if (dart.library.io) 'file_io_io.dart';
