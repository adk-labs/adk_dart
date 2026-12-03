/// Platform-conditional SSRF URL guard for computer-use navigation.
library;

export '_url_guard_stub.dart' if (dart.library.io) '_url_guard_io.dart';
