/// Platform-conditional Google access token resolution helper.
library;

export '_google_access_token_stub.dart'
    if (dart.library.io) '_google_access_token_io.dart';
