import 'package:http/http.dart' as http;

/// Stub implementation: local file reading is unavailable on Web/WASM.
String? readFileAsStringIfExistsSync(String path) => null;

/// Stub implementation: throws [UnsupportedError] on Web/WASM.
String readFileAsStringOrThrowSync(
  String path, {
  required String notFoundMessage,
}) {
  throw UnsupportedError(
    '$notFoundMessage ($path): local file I/O is not supported on this platform.',
  );
}

/// Stub implementation: throws [UnsupportedError] on Web/WASM.
void writeFileAsStringSync(String path, String content) {
  throw UnsupportedError(
    'Cannot write file ($path): local file I/O is not supported on this platform.',
  );
}

/// Stub implementation: returns `false` on Web/WASM.
bool fileExistsSync(String path) => false;

/// Stub implementation: returns [path] unchanged on Web/WASM.
String absoluteFilePath(String path) => path;

/// Stub implementation: returns parent segment of [path].
String parentDirPath(String path) {
  final int idx = path.lastIndexOf('/');
  if (idx <= 0) {
    return '';
  }
  return path.substring(0, idx);
}

/// Platform path separator on Web/WASM.
String get platformPathSeparator => '/';

/// Returns `false` on Web/WASM.
bool isFileSystemException(Object error) => false;

/// Returns `false` on Web/WASM.
bool isIoNetworkException(Object error) => false;

/// Throws an [http.ClientException] on Web/WASM.
Never throwHttpTransportError(String message, {Uri? uri}) =>
    throw http.ClientException(message, uri);

/// Empty exception type matchers on Web/WASM.
Map<Type, bool Function(Object)> get ioExceptionTypeMatchers =>
    const <Type, bool Function(Object)>{};

/// Returns `false` on Web/WASM.
bool matchesIoRetryableFailure(Object entry, Object failure) => false;

/// Returns `false` on Web/WASM.
bool hasMtlsConfig({
  Object? securityContext,
  String? clientCertificatePath,
  String? clientKeyPath,
}) =>
    false;

/// Returns a standard [http.Client] on Web/WASM.
http.Client createMtlsHttpClient({
  Object? securityContext,
  String? clientCertificatePath,
  String? clientKeyPath,
  List<int>? certBytes,
  List<int>? keyBytes,
  List<int>? caBytes,
}) {
  return http.Client();
}
