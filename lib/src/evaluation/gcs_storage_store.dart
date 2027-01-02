/// GCS-like storage abstractions for evaluation persistence.
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Minimal storage abstraction for GCS-like text object operations.
abstract class GcsStorageStore {
  /// Returns whether [bucketName] exists.
  Future<bool> bucketExists(String bucketName);

  /// Returns whether [blobName] exists in [bucketName].
  Future<bool> blobExists(String bucketName, String blobName);

  /// Downloads text contents for [blobName], or `null` if absent.
  Future<String?> downloadText(String bucketName, String blobName);

  /// Uploads [contents] to [blobName] in [bucketName].
  Future<void> uploadText(String bucketName, String blobName, String contents);

  /// Lists blob names in [bucketName], optionally filtered by [prefix].
  Future<List<String>> listBlobNames(String bucketName, {String? prefix});
}

/// HTTP-backed [GcsStorageStore] using the Google Cloud Storage JSON REST API.
class HttpGcsStorageStore implements GcsStorageStore {
  /// Creates a live GCS REST storage store.
  HttpGcsStorageStore({
    http.Client? httpClient,
    this.accessTokenProvider,
    this.apiBaseUrl = 'https://storage.googleapis.com/storage/v1',
    this.uploadBaseUrl = 'https://storage.googleapis.com/upload/storage/v1',
  }) : _httpClient = httpClient ?? http.Client();

  final http.Client _httpClient;

  /// Optional bearer access token provider for GCS requests.
  final Future<String?> Function()? accessTokenProvider;

  /// Base URL for GCS JSON metadata/media API calls.
  final String apiBaseUrl;

  /// Base URL for GCS upload API calls.
  final String uploadBaseUrl;

  Future<Map<String, String>> _headers({String? contentType}) async {
    final String? token = accessTokenProvider != null
        ? await accessTokenProvider!()
        : null;
    return <String, String>{
      if (token != null && token.isNotEmpty) 'authorization': 'Bearer $token',
      'content-type': ?contentType,
    };
  }

  @override
  Future<bool> bucketExists(String bucketName) async {
    final Uri uri = Uri.parse(
      '$apiBaseUrl/b/${Uri.encodeComponent(bucketName)}',
    );
    final http.Response res = await _httpClient.get(
      uri,
      headers: await _headers(),
    );
    if (res.statusCode == 404) {
      return false;
    }
    if (res.statusCode >= 400) {
      throw StateError(
        'GCS bucketExists failed (${res.statusCode}): ${res.body}',
      );
    }
    return true;
  }

  @override
  Future<bool> blobExists(String bucketName, String blobName) async {
    final Uri uri = Uri.parse(
      '$apiBaseUrl/b/${Uri.encodeComponent(bucketName)}/o/${Uri.encodeComponent(blobName)}',
    );
    final http.Response res = await _httpClient.get(
      uri,
      headers: await _headers(),
    );
    if (res.statusCode == 404) {
      return false;
    }
    if (res.statusCode >= 400) {
      throw StateError(
        'GCS blobExists failed (${res.statusCode}): ${res.body}',
      );
    }
    return true;
  }

  @override
  Future<String?> downloadText(String bucketName, String blobName) async {
    final Uri uri = Uri.parse(
      '$apiBaseUrl/b/${Uri.encodeComponent(bucketName)}/o/${Uri.encodeComponent(blobName)}?alt=media',
    );
    final http.Response res = await _httpClient.get(
      uri,
      headers: await _headers(),
    );
    if (res.statusCode == 404) {
      return null;
    }
    if (res.statusCode >= 400) {
      throw StateError(
        'GCS downloadText failed (${res.statusCode}): ${res.body}',
      );
    }
    return utf8.decode(res.bodyBytes);
  }

  @override
  Future<void> uploadText(
    String bucketName,
    String blobName,
    String contents,
  ) async {
    final Uri uri = Uri.parse(
      '$uploadBaseUrl/b/${Uri.encodeComponent(bucketName)}/o',
    ).replace(
      queryParameters: <String, String>{
        'uploadType': 'media',
        'name': blobName,
      },
    );
    final http.Response res = await _httpClient.post(
      uri,
      headers: await _headers(contentType: 'application/json; charset=utf-8'),
      body: utf8.encode(contents),
    );
    if (res.statusCode >= 400) {
      throw StateError(
        'GCS uploadText failed (${res.statusCode}): ${res.body}',
      );
    }
  }

  @override
  Future<List<String>> listBlobNames(
    String bucketName, {
    String? prefix,
  }) async {
    final List<String> names = <String>[];
    String? pageToken;
    do {
      final Uri uri = Uri.parse(
        '$apiBaseUrl/b/${Uri.encodeComponent(bucketName)}/o',
      ).replace(
        queryParameters: <String, String>{
          if (prefix != null && prefix.isNotEmpty) 'prefix': prefix,
          if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
        },
      );
      final http.Response res = await _httpClient.get(
        uri,
        headers: await _headers(),
      );
      if (res.statusCode == 404) {
        return const <String>[];
      }
      if (res.statusCode >= 400) {
        throw StateError(
          'GCS listBlobNames failed (${res.statusCode}): ${res.body}',
        );
      }
      final Object? decoded = jsonDecode(res.body);
      if (decoded is Map) {
        final Object? items = decoded['items'];
        if (items is List) {
          for (final Object? item in items) {
            if (item is Map && item['name'] is String) {
              names.add(item['name'] as String);
            }
          }
        }
        pageToken = decoded['nextPageToken'] as String?;
      } else {
        pageToken = null;
      }
    } while (pageToken != null && pageToken.isNotEmpty);
    names.sort();
    return names;
  }
}

/// Filesystem-backed fake implementation of [GcsStorageStore] for local use.
class FileSystemGcsStorageStore implements GcsStorageStore {
  /// Creates a fake GCS store rooted at [rootDirectory].
  FileSystemGcsStorageStore({String? rootDirectory})
    : _rootDirectory = rootDirectory ?? '.adk/fake_gcs';

  final String _rootDirectory;

  @override
  Future<bool> bucketExists(String bucketName) async {
    return Directory(_bucketDirectory(bucketName)).exists();
  }

  @override
  Future<bool> blobExists(String bucketName, String blobName) async {
    return File(_blobPath(bucketName, blobName)).exists();
  }

  @override
  Future<String?> downloadText(String bucketName, String blobName) async {
    final File file = File(_blobPath(bucketName, blobName));
    if (!await file.exists()) {
      return null;
    }
    return file.readAsString();
  }

  @override
  Future<void> uploadText(
    String bucketName,
    String blobName,
    String contents,
  ) async {
    final File file = File(_blobPath(bucketName, blobName));
    await file.parent.create(recursive: true);
    await file.writeAsString(contents);
  }

  @override
  Future<List<String>> listBlobNames(
    String bucketName, {
    String? prefix,
  }) async {
    final Directory bucketDir = Directory(_bucketDirectory(bucketName));
    if (!await bucketDir.exists()) {
      return <String>[];
    }

    final String? effectivePrefix = prefix == null || prefix.isEmpty
        ? null
        : _normalizePath(prefix);
    final List<String> names = <String>[];
    await for (final FileSystemEntity entity in bucketDir.list(
      recursive: true,
    )) {
      if (entity is! File) {
        continue;
      }
      final String fullPath = _normalizePath(entity.path);
      final String bucketRoot = _normalizePath(bucketDir.path);
      if (!fullPath.startsWith('$bucketRoot/')) {
        continue;
      }
      final String relative = fullPath.substring(bucketRoot.length + 1);
      if (effectivePrefix != null && !relative.startsWith(effectivePrefix)) {
        continue;
      }
      names.add(relative);
    }
    names.sort();
    return names;
  }

  String _bucketDirectory(String bucketName) {
    return _canonicalPath('$_rootDirectory/$bucketName');
  }

  String _blobPath(String bucketName, String blobName) {
    _validateBlobName(blobName);
    final String bucketRoot = _bucketDirectory(bucketName);
    final String blobPath = _canonicalPath('$bucketRoot/$blobName');
    if (!_isPathWithinDirectory(path: blobPath, directory: bucketRoot)) {
      throw ArgumentError(
        'Invalid blobName `$blobName`: path must stay within bucket root.',
      );
    }
    return blobPath;
  }

  void _validateBlobName(String blobName) {
    final String normalized = _normalizePath(blobName);
    if (normalized.isEmpty) {
      throw ArgumentError('blobName must not be empty.');
    }
    if (_isAbsolutePath(normalized)) {
      throw ArgumentError(
        'Invalid blobName `$blobName`: absolute paths are not allowed.',
      );
    }
    final bool hasTraversalSegment = normalized
        .split('/')
        .any((String segment) => segment == '..');
    if (hasTraversalSegment) {
      throw ArgumentError(
        'Invalid blobName `$blobName`: path traversal is not allowed.',
      );
    }
  }
}

String _normalizePath(String path) {
  return path.replaceAll('\\', '/');
}

String _canonicalPath(String path) {
  final Uri normalized = Uri.file(
    File(path).absolute.path,
    windows: Platform.isWindows,
  ).normalizePath();
  return _normalizePath(normalized.toFilePath(windows: Platform.isWindows));
}

bool _isAbsolutePath(String path) {
  final String normalized = _normalizePath(path);
  return normalized.startsWith('/') ||
      RegExp(r'^[a-zA-Z]:/').hasMatch(normalized);
}

bool _isPathWithinDirectory({required String path, required String directory}) {
  if (path == directory) {
    return true;
  }
  final String normalizedDirectory = directory.endsWith('/')
      ? directory
      : '$directory/';
  if (Platform.isWindows) {
    return path.toLowerCase().startsWith(normalizedDirectory.toLowerCase());
  }
  return path.startsWith(normalizedDirectory);
}
