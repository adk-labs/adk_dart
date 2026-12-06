/// Dart VM local file I/O and HTTP client platform helpers.
library;

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Reads [path] as a UTF-8 string if the file exists, or returns `null`.
String? readFileAsStringIfExistsSync(String path) {
  final File file = File(path);
  if (!file.existsSync()) {
    return null;
  }
  return file.readAsStringSync();
}

/// Reads [path] as a UTF-8 string, or throws [FileSystemException] when missing.
String readFileAsStringOrThrowSync(
  String path, {
  required String notFoundMessage,
}) {
  final File file = File(path);
  if (!file.existsSync()) {
    throw FileSystemException(notFoundMessage, path);
  }
  return file.readAsStringSync();
}

/// Writes [content] to [path], creating parent directories if needed.
void writeFileAsStringSync(String path, String content) {
  final File output = File(path);
  if (!output.parent.existsSync()) {
    output.parent.createSync(recursive: true);
  }
  output.writeAsStringSync(content);
}

/// Returns `true` when a file exists at [path].
bool fileExistsSync(String path) => File(path).existsSync();

/// Returns the absolute path for [path].
String absoluteFilePath(String path) => File(path).absolute.path;

/// Returns the parent directory path for [path].
String parentDirPath(String path) => File(path).parent.path;

/// Platform path separator.
String get platformPathSeparator => Platform.pathSeparator;

/// Returns `true` when [error] is a [FileSystemException].
bool isFileSystemException(Object error) => error is FileSystemException;

/// Returns `true` when [error] is a [SocketException] or [HttpException].
bool isIoNetworkException(Object error) =>
    error is SocketException || error is HttpException;

/// Throws an [HttpException] with [message] and optional [uri].
Never throwHttpTransportError(String message, {Uri? uri}) =>
    throw HttpException(message, uri: uri);

/// Type matchers for `dart:io` exceptions used by workflow retry policies.
Map<Type, bool Function(Object)> get ioExceptionTypeMatchers =>
    <Type, bool Function(Object)>{
      IOException: (Object e) => e is IOException,
      OSError: (Object e) => e is OSError,
      FileSystemException: (Object e) => e is FileSystemException,
      SocketException: (Object e) => e is SocketException,
      HttpException: (Object e) => e is HttpException,
    };

/// Matches `dart:io` retryable exception types/names for buffered session retries.
bool matchesIoRetryableFailure(Object entry, Object failure) {
  if (entry is Type) {
    if (entry == IOException && failure is IOException) {
      return true;
    }
    if (entry == SocketException && failure is SocketException) {
      return true;
    }
    if (entry == HttpException && failure is HttpException) {
      return true;
    }
    if (entry == FileSystemException && failure is FileSystemException) {
      return true;
    }
  } else if (entry is String) {
    if (entry == 'IOException' && failure is IOException) {
      return true;
    }
    if (entry == 'SocketException' && failure is SocketException) {
      return true;
    }
    if (entry == 'HttpException' && failure is HttpException) {
      return true;
    }
    if (entry == 'FileSystemException' && failure is FileSystemException) {
      return true;
    }
  }
  return false;
}

/// Returns `true` when mTLS [securityContext] or certificate/key paths are configured.
bool hasMtlsConfig({
  Object? securityContext,
  String? clientCertificatePath,
  String? clientKeyPath,
}) {
  if (securityContext is SecurityContext) {
    return true;
  }
  return clientCertificatePath != null &&
      clientCertificatePath.isNotEmpty &&
      clientKeyPath != null &&
      clientKeyPath.isNotEmpty;
}

/// Creates an HTTP client configured with optional mTLS [securityContext],
/// certificate/key file paths, or PEM bytes.
http.Client createMtlsHttpClient({
  Object? securityContext,
  String? clientCertificatePath,
  String? clientKeyPath,
  List<int>? certBytes,
  List<int>? keyBytes,
  List<int>? caBytes,
}) {
  SecurityContext? resolved =
      securityContext is SecurityContext ? securityContext : null;
  if (resolved == null &&
      clientCertificatePath != null &&
      clientCertificatePath.isNotEmpty &&
      clientKeyPath != null &&
      clientKeyPath.isNotEmpty) {
    final SecurityContext ctx = SecurityContext(withTrustedRoots: true);
    ctx.useCertificateChain(clientCertificatePath);
    ctx.usePrivateKey(clientKeyPath);
    resolved = ctx;
  }
  if (resolved == null &&
      ((certBytes != null && certBytes.isNotEmpty) ||
          (keyBytes != null && keyBytes.isNotEmpty) ||
          (caBytes != null && caBytes.isNotEmpty))) {
    final SecurityContext ctx = SecurityContext(withTrustedRoots: true);
    if (certBytes != null && certBytes.isNotEmpty) {
      ctx.useCertificateChainBytes(certBytes);
    }
    if (keyBytes != null && keyBytes.isNotEmpty) {
      ctx.usePrivateKeyBytes(keyBytes);
    }
    if (caBytes != null && caBytes.isNotEmpty) {
      ctx.setTrustedCertificatesBytes(caBytes);
    }
    resolved = ctx;
  }
  if (resolved == null) {
    return http.Client();
  }
  return IOClient(HttpClient(context: resolved));
}
