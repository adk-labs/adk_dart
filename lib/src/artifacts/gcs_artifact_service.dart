/// Google Cloud Storage artifact service and related transport models.
library;

import 'dart:convert';
import 'dart:io';

import '../errors/input_validation_error.dart';
import '../types/content.dart';
import '../tools/_google_access_token.dart';
import '_gcs_v4_signer.dart';
import 'artifact_util.dart';
import 'base_artifact_service.dart';

export '_gcs_v4_signer.dart'
    show GcsV4SignBytes, RsaPrivateKey, generateGcsV4SignedUrl;

/// Runtime mode for [GcsArtifactService].
enum GcsArtifactMode {
  /// Uses an in-memory map for artifact objects.
  inMemory,

  /// Uses live Google Cloud Storage HTTP APIs.
  live,
}

/// Low-level HTTP request model used by GCS artifact operations.
class GcsArtifactHttpRequest {
  /// Creates an HTTP request wrapper.
  GcsArtifactHttpRequest({
    required this.method,
    required this.uri,
    Map<String, String>? headers,
    List<int>? bodyBytes,
  }) : headers = headers == null
           ? <String, String>{}
           : Map<String, String>.from(headers),
       bodyBytes = bodyBytes == null
           ? const <int>[]
           : List<int>.from(bodyBytes);

  /// HTTP method.
  final String method;

  /// Request URI.
  final Uri uri;

  /// Request headers.
  final Map<String, String> headers;

  /// Raw request body bytes.
  final List<int> bodyBytes;
}

/// Low-level HTTP response model used by GCS artifact operations.
class GcsArtifactHttpResponse {
  /// Creates an HTTP response wrapper.
  GcsArtifactHttpResponse({
    required this.statusCode,
    Map<String, String>? headers,
    List<int>? bodyBytes,
  }) : headers = headers == null
           ? <String, String>{}
           : Map<String, String>.from(headers),
       bodyBytes = bodyBytes == null
           ? const <int>[]
           : List<int>.from(bodyBytes);

  /// HTTP status code.
  final int statusCode;

  /// Response headers.
  final Map<String, String> headers;

  /// Raw response body bytes.
  final List<int> bodyBytes;
}

/// Function that executes one GCS HTTP request.
typedef GcsArtifactHttpRequestProvider =
    Future<GcsArtifactHttpResponse> Function(GcsArtifactHttpRequest request);

/// Function that returns auth headers for GCS requests.
typedef GcsArtifactAuthHeadersProvider = Future<Map<String, String>> Function();

/// Function that generates a signed URL for a GCS object.
typedef GcsSignedUrlGenerator =
    Future<String> Function({
      required String bucketName,
      required String blobName,
      required Duration expiration,
      required String method,
      String? signingVersion,
      Map<String, Object?>? extraOptions,
    });

/// Artifact service implementation backed by Google Cloud Storage.
class GcsArtifactService extends BaseArtifactService {
  /// Creates a GCS artifact service for [bucketName].
  GcsArtifactService(
    String bucketName, {
    GcsArtifactMode mode = GcsArtifactMode.live,
    GcsArtifactHttpRequestProvider? httpRequestProvider,
    GcsArtifactAuthHeadersProvider? authHeadersProvider,
    this._signedUrlGenerator,
    Uri? apiBaseUri,
    Uri? uploadApiBaseUri,
    this._serviceAccountJson,
    this._serviceAccountEmail,
    Uri? iamCredentialsBaseUri,
    this._clock,
  }) : bucketName = _normalizeBucketName(bucketName),
       _mode = mode,
       _httpRequestProvider = mode == GcsArtifactMode.live
           ? (httpRequestProvider ?? _defaultGcsArtifactHttpRequestProvider)
           : httpRequestProvider,
       _authHeadersProvider = mode == GcsArtifactMode.live
           ? (authHeadersProvider ?? _defaultGcsArtifactAuthHeadersProvider)
           : authHeadersProvider,
       _apiBaseUri = apiBaseUri ?? Uri.parse(_defaultApiBaseUri),
       _uploadApiBaseUri =
           uploadApiBaseUri ?? Uri.parse(_defaultUploadApiBaseUri),
       _iamCredentialsBaseUri =
           iamCredentialsBaseUri ?? Uri.parse(_defaultIamCredentialsBaseUri);

  /// Creates an in-memory test-mode GCS artifact service.
  factory GcsArtifactService.inMemory(
    String bucketName, {
    GcsSignedUrlGenerator? signedUrlGenerator,
    String? serviceAccountJson,
    String? serviceAccountEmail,
    Uri? iamCredentialsBaseUri,
    DateTime Function()? clock,
  }) {
    return GcsArtifactService(
      bucketName,
      mode: GcsArtifactMode.inMemory,
      signedUrlGenerator: signedUrlGenerator,
      serviceAccountJson: serviceAccountJson,
      serviceAccountEmail: serviceAccountEmail,
      iamCredentialsBaseUri: iamCredentialsBaseUri,
      clock: clock,
    );
  }

  static const String _defaultApiBaseUri = 'https://storage.googleapis.com';
  static const String _defaultUploadApiBaseUri =
      'https://storage.googleapis.com/upload/storage/v1';
  static const String _defaultIamCredentialsBaseUri =
      'https://iamcredentials.googleapis.com';
  static const String _displayNameMetadataKey = 'adkDisplayName';
  static const String _isTextMetadataKey = 'adkIsText';
  static const String _fileUriMetadataKey = 'adkFileUri';
  static const String _fileMimeTypeMetadataKey = 'adkFileMimeType';
  static const String _legacyFileUriMetadataKey = 'file_uri';
  static const String _legacyArtifactFileUriMetadataKey =
      'adk_artifact_file_uri';
  static const String _legacyArtifactMimeTypeMetadataKey =
      'adk_artifact_mime_type';
  static const String _legacyArtifactIsTextMetadataKey =
      'adk_artifact_is_text';
  static const Set<String> _internalMetadataKeys = <String>{
    _displayNameMetadataKey,
    _isTextMetadataKey,
    _fileUriMetadataKey,
    _fileMimeTypeMetadataKey,
    _legacyFileUriMetadataKey,
    _legacyArtifactFileUriMetadataKey,
    _legacyArtifactMimeTypeMetadataKey,
    _legacyArtifactIsTextMetadataKey,
  };
  static const int _maxSaveVersionAttempts = 10;

  /// GCS bucket name used for artifact objects.
  final String bucketName;
  final GcsArtifactMode _mode;
  final GcsArtifactHttpRequestProvider? _httpRequestProvider;
  final GcsArtifactAuthHeadersProvider? _authHeadersProvider;
  final GcsSignedUrlGenerator? _signedUrlGenerator;
  final Uri _apiBaseUri;
  final Uri _uploadApiBaseUri;
  final String? _serviceAccountJson;
  final String? _serviceAccountEmail;
  final Uri _iamCredentialsBaseUri;
  final DateTime Function()? _clock;
  final Map<String, _GcsBlob> _blobs = <String, _GcsBlob>{};

  String? _normalizeMimeType(String? value) {
    final String? trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return null;
    }
    return trimmed;
  }

  /// Validates an `artifact://` [fileUri] reference against the caller scope.
  ///
  /// No-op for non-reference URIs. Throws [InputValidationError] when the
  /// reference cannot be parsed or escapes the caller's app, user, or session
  /// scope.
  void _validateFileUriReferenceScope(
    String fileUri, {
    required String appName,
    required String userId,
    required String? sessionId,
  }) {
    if (!fileUri.startsWith('artifact://')) {
      return;
    }
    final ParsedArtifactUri? parsedUri = parseArtifactUri(fileUri);
    if (parsedUri == null) {
      throw InputValidationError('Invalid artifact reference URI: $fileUri');
    }
    validateArtifactReferenceScope(
      appName: appName,
      userId: userId,
      sessionId: sessionId,
      parsedUri: parsedUri,
    );
  }

  /// Resolves an `artifact://` [fileUri] reference to its target artifact.
  ///
  /// Returns `null` when [fileUri] is not an artifact reference. Throws
  /// [InputValidationError] when the reference cannot be parsed or escapes the
  /// caller's scope, otherwise dereferences it by loading the target artifact.
  Future<Part?>? _dereferenceFileUri(
    String fileUri, {
    required String appName,
    required String userId,
    required String? sessionId,
    required int remainingDepth,
  }) {
    if (!fileUri.startsWith('artifact://')) {
      return null;
    }
    final ParsedArtifactUri parsedUri = resolveArtifactReference(
      fileUri: fileUri,
      appName: appName,
      userId: userId,
      sessionId: sessionId,
      remainingDepth: remainingDepth,
    );
    return _loadArtifactInternal(
      appName: parsedUri.appName,
      userId: parsedUri.userId,
      filename: parsedUri.filename,
      sessionId: parsedUri.sessionId,
      version: parsedUri.version,
      remainingDepth: remainingDepth - 1,
    );
  }

  String _canonicalUriForBlob(String blobName) {
    return 'gs://$bucketName/$blobName';
  }

  static final RegExp _validVersionPattern = RegExp(r'^(?:0|[1-9][0-9]*)$');

  bool _isValidVersion(String version) {
    return _validVersionPattern.hasMatch(version);
  }

  String? _versionedFilename(String fnAndVersion) {
    final int lastSlash = fnAndVersion.lastIndexOf('/');
    if (lastSlash <= 0) {
      return null;
    }
    final String filename = fnAndVersion.substring(0, lastSlash);
    final String version = fnAndVersion.substring(lastSlash + 1);
    if (!_isValidVersion(version)) {
      return null;
    }
    return filename;
  }

  int? _parseVersion(String blobName, String prefix) {
    if (!blobName.startsWith(prefix)) {
      return null;
    }
    final String suffix = blobName.substring(prefix.length);
    if (suffix.isEmpty || suffix.contains('/')) {
      return null;
    }
    if (!_isValidVersion(suffix)) {
      return null;
    }
    return int.tryParse(suffix);
  }

  Map<String, Object?> _userMetadata(Map<String, Object?>? source) {
    if (source == null || source.isEmpty) {
      return <String, Object?>{};
    }
    final Map<String, Object?> result = <String, Object?>{};
    source.forEach((String key, Object? value) {
      if (!_internalMetadataKeys.contains(key)) {
        result[key] = value;
      }
    });
    return result;
  }

  String? _getFileUriFromMetadata(Map<String, String> metadata) {
    return _normalizeMimeType(metadata[_fileUriMetadataKey]) ??
        _normalizeMimeType(metadata[_legacyArtifactFileUriMetadataKey]) ??
        _normalizeMimeType(metadata[_legacyFileUriMetadataKey]);
  }

  String? _getFileMimeTypeFromMetadata(Map<String, String> metadata) {
    return _normalizeMimeType(metadata[_fileMimeTypeMetadataKey]) ??
        _normalizeMimeType(metadata[_legacyArtifactMimeTypeMetadataKey]);
  }

  bool _isTextMetadata(Map<String, String> metadata) {
    return metadata[_isTextMetadataKey] == 'true' ||
        metadata[_legacyArtifactIsTextMetadataKey] == 'true';
  }

  bool _fileHasUserNamespace(String filename) {
    return filename.startsWith('user:');
  }

  String _getBlobPrefix(
    String appName,
    String userId,
    String filename,
    String? sessionId,
  ) {
    validatePathSegment(appName, 'app_name');
    validatePathSegment(userId, 'user_id');
    if (_fileHasUserNamespace(filename)) {
      return '$appName/$userId/user/$filename';
    }
    if (sessionId == null) {
      return '$appName/$userId/user/user:$filename';
    }
    if (sessionId.isEmpty) {
      throw InputValidationError(
        'Session ID must be provided for session-scoped artifacts.',
      );
    }
    validatePathSegment(sessionId, 'session_id');
    return '$appName/$userId/$sessionId/$filename';
  }

  String _getBlobName(
    String appName,
    String userId,
    String filename,
    int version,
    String? sessionId,
  ) {
    return '${_getBlobPrefix(appName, userId, filename, sessionId)}/$version';
  }

  /// Saves [artifact] to GCS and returns the newly created version number.
  @override
  Future<int> saveArtifact({
    required String appName,
    required String userId,
    required String filename,
    required Part artifact,
    String? sessionId,
    Map<String, Object?>? customMetadata,
  }) async {
    if (_mode == GcsArtifactMode.inMemory) {
      return _saveArtifactInMemory(
        appName: appName,
        userId: userId,
        filename: filename,
        artifact: artifact,
        sessionId: sessionId,
        customMetadata: customMetadata,
      );
    }
    return _saveArtifactLive(
      appName: appName,
      userId: userId,
      filename: filename,
      artifact: artifact,
      sessionId: sessionId,
      customMetadata: customMetadata,
    );
  }

  /// Loads an artifact payload by [filename] and optional [version].
  ///
  /// Returns `null` when the artifact or version does not exist.
  @override
  Future<Part?> loadArtifact({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
    int? version,
  }) async {
    return _loadArtifactInternal(
      appName: appName,
      userId: userId,
      filename: filename,
      sessionId: sessionId,
      version: version,
      remainingDepth: maxArtifactReferenceDepth,
    );
  }

  Future<Part?> _loadArtifactInternal({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
    int? version,
    required int remainingDepth,
  }) async {
    if (_mode == GcsArtifactMode.inMemory) {
      return _loadArtifactInMemory(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
        version: version,
        remainingDepth: remainingDepth,
      );
    }
    return _loadArtifactLive(
      appName: appName,
      userId: userId,
      filename: filename,
      sessionId: sessionId,
      version: version,
      remainingDepth: remainingDepth,
    );
  }

  /// Lists artifact keys available to [userId] and optional [sessionId].
  @override
  Future<List<String>> listArtifactKeys({
    required String appName,
    required String userId,
    String? sessionId,
  }) async {
    validatePathSegment(appName, 'app_name');
    validatePathSegment(userId, 'user_id');
    if (sessionId != null) {
      validatePathSegment(sessionId, 'session_id');
    }
    if (_mode == GcsArtifactMode.inMemory) {
      return _listArtifactKeysInMemory(
        appName: appName,
        userId: userId,
        sessionId: sessionId,
      );
    }
    return _listArtifactKeysLive(
      appName: appName,
      userId: userId,
      sessionId: sessionId,
    );
  }

  /// Deletes all stored versions for [filename] when present.
  @override
  Future<void> deleteArtifact({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    if (_mode == GcsArtifactMode.inMemory) {
      return _deleteArtifactInMemory(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
      );
    }
    return _deleteArtifactLive(
      appName: appName,
      userId: userId,
      filename: filename,
      sessionId: sessionId,
    );
  }

  /// Lists available version numbers for [filename].
  @override
  Future<List<int>> listVersions({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    if (_mode == GcsArtifactMode.inMemory) {
      return _listVersionsInMemory(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
      );
    }
    return _listVersionsLive(
      appName: appName,
      userId: userId,
      filename: filename,
      sessionId: sessionId,
    );
  }

  /// Lists full version metadata records for [filename].
  @override
  Future<List<ArtifactVersion>> listArtifactVersions({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    if (_mode == GcsArtifactMode.inMemory) {
      return _listArtifactVersionsInMemory(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
      );
    }
    return _listArtifactVersionsLive(
      appName: appName,
      userId: userId,
      filename: filename,
      sessionId: sessionId,
    );
  }

  /// Returns metadata for one artifact version, or `null` when missing.
  @override
  Future<ArtifactVersion?> getArtifactVersion({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
    int? version,
  }) async {
    if (_mode == GcsArtifactMode.inMemory) {
      return _getArtifactVersionInMemory(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
        version: version,
      );
    }
    return _getArtifactVersionLive(
      appName: appName,
      userId: userId,
      filename: filename,
      sessionId: sessionId,
      version: version,
    );
  }

  Future<int> _saveArtifactInMemory({
    required String appName,
    required String userId,
    required String filename,
    required Part artifact,
    String? sessionId,
    Map<String, Object?>? customMetadata,
  }) async {
    if (sessionId == null) {
      if (!_fileHasUserNamespace(filename)) {
        filename = 'user:$filename';
      }
    } else if (!_fileHasUserNamespace(filename)) {
      if (sessionId.isEmpty) {
        throw InputValidationError(
          'Session ID must be provided for session-scoped artifacts.',
        );
      }
      validateSessionIdForFlatStorage(sessionId);
    }
    final List<int> versions = await _listVersionsInMemory(
      appName: appName,
      userId: userId,
      filename: filename,
      sessionId: sessionId,
    );
    final int version = versions.isEmpty ? 0 : (versions.last + 1);

    late final List<int> data;
    String? contentType;
    String? fileUri;
    String? displayName;
    bool isText = false;
    if (artifact.inlineData != null) {
      data = List<int>.from(artifact.inlineData!.data);
      contentType = _normalizeMimeType(artifact.inlineData!.mimeType);
      displayName = artifact.inlineData!.displayName;
    } else if (artifact.text != null) {
      data = utf8.encode(artifact.text!);
      contentType = 'text/plain';
      isText = true;
    } else if (artifact.fileData != null) {
      final String parsedUri = artifact.fileData!.fileUri.trim();
      if (parsedUri.isEmpty) {
        throw InputValidationError(
          'Artifact file_data.file_uri must be provided.',
        );
      }
      _validateFileUriReferenceScope(
        parsedUri,
        appName: appName,
        userId: userId,
        sessionId: sessionId,
      );
      data = const <int>[];
      contentType = _normalizeMimeType(artifact.fileData!.mimeType);
      fileUri = _normalizeCanonicalFileUri(parsedUri);
      final String? fileDisplayName = artifact.fileData!.displayName;
      if (fileDisplayName != null && fileDisplayName.isNotEmpty) {
        displayName = fileDisplayName;
      }
    } else {
      throw InputValidationError(
        'Artifact must have either inline_data, text, or file_data.',
      );
    }

    final String blobName = _getBlobName(
      appName,
      userId,
      filename,
      version,
      sessionId,
    );
    _blobs[blobName] = _GcsBlob(
      data: data,
      contentType: contentType,
      createTime: DateTime.now().toUtc(),
      metadata: _userMetadata(customMetadata),
      fileUri: fileUri,
      displayName: displayName,
      isText: isText,
    );

    return version;
  }

  Future<int> _saveArtifactLive({
    required String appName,
    required String userId,
    required String filename,
    required Part artifact,
    String? sessionId,
    Map<String, Object?>? customMetadata,
  }) async {
    if (sessionId == null) {
      if (!_fileHasUserNamespace(filename)) {
        filename = 'user:$filename';
      }
    } else if (!_fileHasUserNamespace(filename)) {
      if (sessionId.isEmpty) {
        throw InputValidationError(
          'Session ID must be provided for session-scoped artifacts.',
        );
      }
      validateSessionIdForFlatStorage(sessionId);
    }
    final List<int> versions = await _listVersionsLive(
      appName: appName,
      userId: userId,
      filename: filename,
      sessionId: sessionId,
    );
    int version = versions.isEmpty ? 0 : (versions.last + 1);

    late final List<int> data;
    String? contentType;
    String? fileUri;
    final Map<String, String> metadata = _toGcsMetadata(customMetadata);
    if (artifact.inlineData != null) {
      data = List<int>.from(artifact.inlineData!.data);
      contentType = _normalizeMimeType(artifact.inlineData!.mimeType);
      final String? displayName = artifact.inlineData!.displayName;
      if (displayName != null && displayName.isNotEmpty) {
        metadata[_displayNameMetadataKey] = displayName;
      }
    } else if (artifact.text != null) {
      data = utf8.encode(artifact.text!);
      contentType = 'text/plain';
      metadata[_isTextMetadataKey] = 'true';
    } else if (artifact.fileData != null) {
      final String parsedUri = artifact.fileData!.fileUri.trim();
      if (parsedUri.isEmpty) {
        throw InputValidationError(
          'Artifact file_data.file_uri must be provided.',
        );
      }
      _validateFileUriReferenceScope(
        parsedUri,
        appName: appName,
        userId: userId,
        sessionId: sessionId,
      );
      data = const <int>[];
      contentType = _normalizeMimeType(artifact.fileData!.mimeType);
      fileUri = _normalizeCanonicalFileUri(parsedUri);
      final String? fileDisplayName = artifact.fileData!.displayName;
      if (fileDisplayName != null && fileDisplayName.isNotEmpty) {
        metadata[_displayNameMetadataKey] = fileDisplayName;
      }
      metadata[_fileUriMetadataKey] = fileUri;
      if (contentType != null) {
        metadata[_fileMimeTypeMetadataKey] = contentType;
      }
    } else {
      throw InputValidationError(
        'Artifact must have either inline_data, text, or file_data.',
      );
    }

    int attemptsLeft = _maxSaveVersionAttempts;
    while (true) {
      final String blobName = _getBlobName(
        appName,
        userId,
        filename,
        version,
        sessionId,
      );

      final GcsArtifactHttpResponse uploadResponse;
      if (metadata.isNotEmpty) {
        const String boundary = 'adk_gcs_multipart_boundary';
        final Map<String, Object?> metaJson = <String, Object?>{
          'name': blobName,
          'contentType': ?contentType,
          'metadata': metadata,
        };
        final List<int> multipartBody = <int>[
          ...utf8.encode(
            '--$boundary\r\n'
            'Content-Type: application/json; charset=UTF-8\r\n\r\n'
            '${jsonEncode(metaJson)}\r\n'
            '--$boundary\r\n'
            'Content-Type: ${contentType ?? 'application/octet-stream'}\r\n\r\n',
          ),
          ...data,
          ...utf8.encode('\r\n--$boundary--\r\n'),
        ];
        uploadResponse = await _sendLiveRequest(
          method: 'POST',
          uri: _buildUri(
            baseUri: _uploadApiBaseUri,
            pathSegments: <String>['b', bucketName, 'o'],
            queryParameters: const <String, String>{
              'uploadType': 'multipart',
              'ifGenerationMatch': '0',
            },
          ),
          headers: const <String, String>{
            'content-type': 'multipart/related; boundary=$boundary',
          },
          bodyBytes: multipartBody,
        );
      } else {
        uploadResponse = await _sendLiveRequest(
          method: 'POST',
          uri: _buildUploadObjectUri(blobName, ifGenerationMatch: 0),
          headers: <String, String>{'content-type': ?contentType},
          bodyBytes: data,
        );
      }
      if (uploadResponse.statusCode == 412) {
        attemptsLeft -= 1;
        if (attemptsLeft <= 0) {
          throw StateError(
            'GCS artifact upload failed (412 Precondition Failed) for '
            'gs://$bucketName/$blobName.',
          );
        }
        version += 1;
        continue;
      }
      if (uploadResponse.statusCode >= 400) {
        throw StateError(
          'GCS artifact upload failed (${uploadResponse.statusCode}) for '
          'gs://$bucketName/$blobName.',
        );
      }

      return version;
    }
  }

  Future<Part?> _loadArtifactInMemory({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
    int? version,
    required int remainingDepth,
  }) async {
    int? versionToLoad = version;
    if (versionToLoad == null) {
      final List<int> versions = await _listVersionsInMemory(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
      );
      if (versions.isEmpty) {
        return null;
      }
      versionToLoad = versions.last;
    }

    final String blobName = _getBlobName(
      appName,
      userId,
      filename,
      versionToLoad,
      sessionId,
    );
    final _GcsBlob? blob = _blobs[blobName];
    if (blob == null) {
      return null;
    }
    final String? fileUri = blob.fileUri;
    if (fileUri != null && fileUri.isNotEmpty) {
      final Future<Part?>? dereferenced = _dereferenceFileUri(
        fileUri,
        appName: appName,
        userId: userId,
        sessionId: sessionId,
        remainingDepth: remainingDepth,
      );
      if (dereferenced != null) {
        return dereferenced;
      }
      return Part.fromFileData(
        fileUri: fileUri,
        mimeType: blob.contentType,
        displayName: (blob.displayName?.isNotEmpty ?? false)
            ? blob.displayName
            : null,
      );
    }
    if (blob.isText) {
      return Part.text(utf8.decode(blob.data, allowMalformed: true));
    }

    final Part loaded = Part.fromInlineData(
      mimeType: blob.contentType ?? 'application/octet-stream',
      data: blob.data,
      displayName: blob.displayName,
    );
    if (isRewindTombstone(loaded)) {
      return null;
    }
    return loaded;
  }

  Future<Part?> _loadArtifactLive({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
    int? version,
    required int remainingDepth,
  }) async {
    int? versionToLoad = version;
    if (versionToLoad == null) {
      final List<int> versions = await _listVersionsLive(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
      );
      if (versions.isEmpty) {
        return null;
      }
      versionToLoad = versions.last;
    }

    final String blobName = _getBlobName(
      appName,
      userId,
      filename,
      versionToLoad,
      sessionId,
    );
    final Map<String, Object?>? blobMetadata = await _getObjectMetadata(
      blobName,
    );
    if (blobMetadata == null) {
      return null;
    }

    final Map<String, String> metadata = _asStringMap(blobMetadata['metadata']);
    final String? fileUri = _getFileUriFromMetadata(metadata);
    final String? rawDisplayName = _asNullableString(
      metadata[_displayNameMetadataKey],
    );
    final String? displayName =
        (rawDisplayName != null && rawDisplayName.isNotEmpty)
        ? rawDisplayName
        : null;
    final String? blobContentType = _normalizeMimeType(
      _asNullableString(blobMetadata['contentType']),
    );
    if (fileUri != null) {
      final Future<Part?>? dereferenced = _dereferenceFileUri(
        fileUri,
        appName: appName,
        userId: userId,
        sessionId: sessionId,
        remainingDepth: remainingDepth,
      );
      if (dereferenced != null) {
        return dereferenced;
      }
      final String? resolvedMimeType =
          _getFileMimeTypeFromMetadata(metadata) ?? blobContentType;
      return Part.fromFileData(
        fileUri: _normalizeCanonicalFileUri(fileUri),
        mimeType: resolvedMimeType,
        displayName: displayName,
      );
    }

    final GcsArtifactHttpResponse mediaResponse = await _sendLiveRequest(
      method: 'GET',
      uri: _buildObjectMediaUri(blobName),
    );
    if (mediaResponse.statusCode == 404) {
      return null;
    }
    if (mediaResponse.statusCode >= 400) {
      throw StateError(
        'GCS artifact load failed (${mediaResponse.statusCode}) for '
        'gs://$bucketName/$blobName.',
      );
    }
    if (_isTextMetadata(metadata)) {
      return Part.text(
        utf8.decode(mediaResponse.bodyBytes, allowMalformed: true),
      );
    }

    final Part loaded = Part.fromInlineData(
      mimeType: blobContentType ?? 'application/octet-stream',
      data: mediaResponse.bodyBytes,
      displayName: displayName,
    );
    if (isRewindTombstone(loaded)) {
      return null;
    }
    return loaded;
  }

  Future<List<String>> _listArtifactKeysInMemory({
    required String appName,
    required String userId,
    String? sessionId,
  }) async {
    final Set<String> filenames = <String>{};

    if (sessionId != null && sessionId.isNotEmpty) {
      final String sessionPrefix = '$appName/$userId/$sessionId/';
      for (final String blobName in _blobs.keys) {
        if (!blobName.startsWith(sessionPrefix)) {
          continue;
        }
        final String rest = blobName.substring(sessionPrefix.length);
        final String? filename = _versionedFilename(rest);
        if (filename != null && !_fileHasUserNamespace(filename)) {
          filenames.add(filename);
        }
      }
    }

    final String userPrefix = '$appName/$userId/user/';
    for (final String blobName in _blobs.keys) {
      if (!blobName.startsWith(userPrefix)) {
        continue;
      }
      final String rest = blobName.substring(userPrefix.length);
      final String? filename = _versionedFilename(rest);
      if (filename != null && _fileHasUserNamespace(filename)) {
        filenames.add(filename);
      }
    }

    final List<String> sorted = filenames.toList()..sort();
    return sorted;
  }

  Future<List<String>> _listArtifactKeysLive({
    required String appName,
    required String userId,
    String? sessionId,
  }) async {
    final Set<String> filenames = <String>{};

    if (sessionId != null && sessionId.isNotEmpty) {
      final String sessionPrefix = '$appName/$userId/$sessionId/';
      final List<String> sessionBlobNames = await _listObjectNames(
        prefix: sessionPrefix,
      );
      for (final String blobName in sessionBlobNames) {
        if (!blobName.startsWith(sessionPrefix)) {
          continue;
        }
        final String rest = blobName.substring(sessionPrefix.length);
        final String? filename = _versionedFilename(rest);
        if (filename != null && !_fileHasUserNamespace(filename)) {
          filenames.add(filename);
        }
      }
    }

    final String userPrefix = '$appName/$userId/user/';
    final List<String> userBlobNames = await _listObjectNames(
      prefix: userPrefix,
    );
    for (final String blobName in userBlobNames) {
      if (!blobName.startsWith(userPrefix)) {
        continue;
      }
      final String rest = blobName.substring(userPrefix.length);
      final String? filename = _versionedFilename(rest);
      if (filename != null && _fileHasUserNamespace(filename)) {
        filenames.add(filename);
      }
    }

    final List<String> sorted = filenames.toList()..sort();
    return sorted;
  }

  Future<void> _deleteArtifactInMemory({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    final List<int> versions = await _listVersionsInMemory(
      appName: appName,
      userId: userId,
      filename: filename,
      sessionId: sessionId,
    );

    for (final int version in versions) {
      final String blobName = _getBlobName(
        appName,
        userId,
        filename,
        version,
        sessionId,
      );
      _blobs.remove(blobName);
    }
  }

  Future<void> _deleteArtifactLive({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    final List<int> versions = await _listVersionsLive(
      appName: appName,
      userId: userId,
      filename: filename,
      sessionId: sessionId,
    );

    for (final int version in versions) {
      final String blobName = _getBlobName(
        appName,
        userId,
        filename,
        version,
        sessionId,
      );
      final GcsArtifactHttpResponse response = await _sendLiveRequest(
        method: 'DELETE',
        uri: _buildObjectMetadataUri(blobName),
      );
      if (response.statusCode == 404) {
        continue;
      }
      if (response.statusCode >= 400) {
        throw StateError(
          'GCS artifact delete failed (${response.statusCode}) for '
          'gs://$bucketName/$blobName.',
        );
      }
    }
  }

  Future<List<int>> _listVersionsInMemory({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    final String prefix =
        '${_getBlobPrefix(appName, userId, filename, sessionId)}/';

    final List<int> versions = <int>[];
    for (final String blobName in _blobs.keys) {
      final int? version = _parseVersion(blobName, prefix);
      if (version != null) {
        versions.add(version);
      }
    }
    versions.sort();
    return versions;
  }

  Future<List<int>> _listVersionsLive({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    final String prefix =
        '${_getBlobPrefix(appName, userId, filename, sessionId)}/';
    final List<String> blobNames = await _listObjectNames(prefix: prefix);
    final List<int> versions = <int>[];
    for (final String blobName in blobNames) {
      final int? version = _parseVersion(blobName, prefix);
      if (version != null) {
        versions.add(version);
      }
    }
    versions.sort();
    return versions;
  }

  Future<List<ArtifactVersion>> _listArtifactVersionsInMemory({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    final List<int> versions = await _listVersionsInMemory(
      appName: appName,
      userId: userId,
      filename: filename,
      sessionId: sessionId,
    );

    final List<ArtifactVersion> artifactVersions = <ArtifactVersion>[];
    for (final int version in versions) {
      final String blobName = _getBlobName(
        appName,
        userId,
        filename,
        version,
        sessionId,
      );
      final _GcsBlob? blob = _blobs[blobName];
      if (blob == null) {
        continue;
      }
      artifactVersions.add(
        ArtifactVersion(
          version: version,
          canonicalUri: _canonicalUriForBlob(blobName),
          createTime: blob.createTime.millisecondsSinceEpoch / 1000,
          mimeType: blob.contentType,
          customMetadata: _userMetadata(blob.metadata),
        ),
      );
    }

    artifactVersions.sort((ArtifactVersion a, ArtifactVersion b) {
      return a.version.compareTo(b.version);
    });
    return artifactVersions;
  }

  Future<List<ArtifactVersion>> _listArtifactVersionsLive({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    final String prefix =
        '${_getBlobPrefix(appName, userId, filename, sessionId)}/';
    final List<Map<String, Object?>> items = await _listObjectItems(
      prefix: prefix,
    );

    final List<ArtifactVersion> artifactVersions = <ArtifactVersion>[];
    for (final Map<String, Object?> item in items) {
      final String? blobName = _asNullableString(item['name']);
      if (blobName == null || blobName.isEmpty) {
        continue;
      }
      final int? version = _parseVersion(blobName, prefix);
      if (version == null) {
        continue;
      }
      final bool hasInlineMetadata =
          item.containsKey('contentType') ||
          item.containsKey('metadata') ||
          item.containsKey('timeCreated') ||
          item.containsKey('updated');
      if (hasInlineMetadata) {
        final Map<String, String> metadata = _asStringMap(item['metadata']);
        artifactVersions.add(
          ArtifactVersion(
            version: version,
            canonicalUri: 'gs://$bucketName/$blobName',
            createTime: _resolveCreateTimeSeconds(item),
            mimeType:
                _normalizeMimeType(_asNullableString(item['contentType'])) ??
                _getFileMimeTypeFromMetadata(metadata),
            customMetadata: _toArtifactCustomMetadata(metadata),
          ),
        );
        continue;
      }
      final ArtifactVersion? artifactVersion = await _getArtifactVersionLive(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
        version: version,
      );
      if (artifactVersion != null) {
        artifactVersions.add(artifactVersion);
      }
    }
    artifactVersions.sort((ArtifactVersion a, ArtifactVersion b) {
      return a.version.compareTo(b.version);
    });
    return artifactVersions;
  }

  Future<ArtifactVersion?> _getArtifactVersionInMemory({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
    int? version,
  }) async {
    int? versionToRead = version;
    if (versionToRead == null) {
      final List<int> versions = await _listVersionsInMemory(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
      );
      if (versions.isEmpty) {
        return null;
      }
      versionToRead = versions.last;
    }

    final String blobName = _getBlobName(
      appName,
      userId,
      filename,
      versionToRead,
      sessionId,
    );
    final _GcsBlob? blob = _blobs[blobName];
    if (blob == null) {
      return null;
    }

    return ArtifactVersion(
      version: versionToRead,
      canonicalUri: _canonicalUriForBlob(blobName),
      createTime: blob.createTime.millisecondsSinceEpoch / 1000,
      mimeType: blob.contentType,
      customMetadata: _userMetadata(blob.metadata),
    );
  }

  Future<ArtifactVersion?> _getArtifactVersionLive({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
    int? version,
  }) async {
    int? versionToRead = version;
    if (versionToRead == null) {
      final List<int> versions = await _listVersionsLive(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
      );
      if (versions.isEmpty) {
        return null;
      }
      versionToRead = versions.last;
    }

    final String blobName = _getBlobName(
      appName,
      userId,
      filename,
      versionToRead,
      sessionId,
    );
    final Map<String, Object?>? blobMetadata = await _getObjectMetadata(
      blobName,
    );
    if (blobMetadata == null) {
      return null;
    }

    final Map<String, String> metadata = _asStringMap(blobMetadata['metadata']);
    final String canonicalUri = 'gs://$bucketName/$blobName';

    return ArtifactVersion(
      version: versionToRead,
      canonicalUri: canonicalUri,
      createTime: _resolveCreateTimeSeconds(blobMetadata),
      mimeType:
          _normalizeMimeType(_asNullableString(blobMetadata['contentType'])) ??
          _getFileMimeTypeFromMetadata(metadata),
      customMetadata: _toArtifactCustomMetadata(metadata),
    );
  }

  /// Generates an authenticated browser URL for an artifact, or `null` if
  /// missing or referencing an external non-`artifact://` URI.
  Future<String?> getAuthenticatedUrl({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
    int? version,
    int remainingDepth = maxArtifactReferenceDepth,
  }) async {
    int? versionToRead = version;
    if (versionToRead == null) {
      final List<int> versions = await listVersions(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
      );
      if (versions.isEmpty) {
        return null;
      }
      versionToRead = versions.last;
    }

    final String blobName = _getBlobName(
      appName,
      userId,
      filename,
      versionToRead,
      sessionId,
    );

    String? fileUri;
    if (_mode == GcsArtifactMode.inMemory) {
      final _GcsBlob? blob = _blobs[blobName];
      if (blob == null) {
        return null;
      }
      fileUri = blob.fileUri;
    } else {
      final Map<String, Object?>? blobMetadata = await _getObjectMetadata(
        blobName,
      );
      if (blobMetadata == null) {
        return null;
      }
      final Map<String, String> metadata = _asStringMap(
        blobMetadata['metadata'],
      );
      fileUri = _getFileUriFromMetadata(metadata);
    }

    if (fileUri != null && fileUri.isNotEmpty) {
      if (fileUri.startsWith('artifact://')) {
        final ParsedArtifactUri parsedUri = resolveArtifactReference(
          fileUri: fileUri,
          appName: appName,
          userId: userId,
          sessionId: sessionId,
          remainingDepth: remainingDepth,
        );
        return getAuthenticatedUrl(
          appName: parsedUri.appName,
          userId: parsedUri.userId,
          filename: parsedUri.filename,
          sessionId: parsedUri.sessionId,
          version: parsedUri.version,
          remainingDepth: remainingDepth - 1,
        );
      }
      return null;
    }

    final String quotedBlobName = blobName
        .split('/')
        .map(Uri.encodeComponent)
        .join('/');
    return 'https://storage.cloud.google.com/$bucketName/$quotedBlobName';
  }

  /// Generates a time-limited signed URL for an artifact, or `null` if missing
  /// or referencing an external non-`artifact://` URI.
  Future<String?> getSignedUrl({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
    int? version,
    Duration? expiration,
    String method = 'GET',
    String? signingVersion,
    Map<String, Object?>? extraSigningOptions,
    int remainingDepth = maxArtifactReferenceDepth,
  }) async {
    int? versionToRead = version;
    if (versionToRead == null) {
      final List<int> versions = await listVersions(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: sessionId,
      );
      if (versions.isEmpty) {
        return null;
      }
      versionToRead = versions.last;
    }

    final String blobName = _getBlobName(
      appName,
      userId,
      filename,
      versionToRead,
      sessionId,
    );

    String? fileUri;
    if (_mode == GcsArtifactMode.inMemory) {
      final _GcsBlob? blob = _blobs[blobName];
      if (blob == null) {
        return null;
      }
      fileUri = blob.fileUri;
    } else {
      final Map<String, Object?>? blobMetadata = await _getObjectMetadata(
        blobName,
      );
      if (blobMetadata == null) {
        return null;
      }
      final Map<String, String> metadata = _asStringMap(
        blobMetadata['metadata'],
      );
      fileUri = _getFileUriFromMetadata(metadata);
    }

    if (fileUri != null && fileUri.isNotEmpty) {
      if (fileUri.startsWith('artifact://')) {
        final ParsedArtifactUri parsedUri = resolveArtifactReference(
          fileUri: fileUri,
          appName: appName,
          userId: userId,
          sessionId: sessionId,
          remainingDepth: remainingDepth,
        );
        return getSignedUrl(
          appName: parsedUri.appName,
          userId: parsedUri.userId,
          filename: parsedUri.filename,
          sessionId: parsedUri.sessionId,
          version: parsedUri.version,
          expiration: expiration,
          method: method,
          signingVersion: signingVersion,
          extraSigningOptions: extraSigningOptions,
          remainingDepth: remainingDepth - 1,
        );
      }
      return null;
    }

    final Duration effectiveExpiration =
        expiration ?? const Duration(hours: 1);
    final GcsSignedUrlGenerator? generator = _signedUrlGenerator;
    if (generator != null) {
      return generator(
        bucketName: bucketName,
        blobName: blobName,
        expiration: effectiveExpiration,
        method: method,
        signingVersion: signingVersion,
        extraOptions: extraSigningOptions,
      );
    }

    if (signingVersion != null && signingVersion.toLowerCase() != 'v4') {
      throw UnsupportedError(
        'Built-in GCS signing only supports v4; got $signingVersion.',
      );
    }

    final Map<String, String>? extraHeaders =
        extraSigningOptions?['headers'] is Map
        ? (extraSigningOptions!['headers'] as Map).map(
            (Object? k, Object? v) => MapEntry('$k', '$v'),
          )
        : null;
    final Map<String, String>? extraQuery =
        extraSigningOptions?['query_parameters'] is Map
        ? (extraSigningOptions!['query_parameters'] as Map).map(
            (Object? k, Object? v) => MapEntry('$k', '$v'),
          )
        : null;
    final String? contentType = extraSigningOptions?['content_type'] as String?;
    final DateTime now = (_clock ?? DateTime.now)();
    final String storageHost = _apiBaseUri.host.isEmpty
        ? 'storage.googleapis.com'
        : _apiBaseUri.host;

    final ({String clientEmail, RsaPrivateKey privateKey})? localCredentials =
        await _resolveLocalServiceAccountKey(extraSigningOptions);
    if (localCredentials != null) {
      return generateGcsV4SignedUrl(
        bucketName: bucketName,
        blobName: blobName,
        serviceAccountEmail: localCredentials.clientEmail,
        signBytes: (List<int> data) async =>
            localCredentials.privateKey.signSha256(data),
        expiration: effectiveExpiration,
        method: method,
        now: now,
        storageHost: storageHost,
        contentType: contentType,
        headers: extraHeaders,
        queryParameters: extraQuery,
      );
    }

    final String? iamEmail = await _resolveIamSignerEmail(extraSigningOptions);
    if (iamEmail != null) {
      final String accessToken = await _resolveIamAccessToken(
        extraSigningOptions,
      );
      return generateGcsV4SignedUrl(
        bucketName: bucketName,
        blobName: blobName,
        serviceAccountEmail: iamEmail,
        signBytes: (List<int> data) => _signBlobViaIam(
          serviceAccountEmail: iamEmail,
          accessToken: accessToken,
          payloadBytes: data,
        ),
        expiration: effectiveExpiration,
        method: method,
        now: now,
        storageHost: storageHost,
        contentType: contentType,
        headers: extraHeaders,
        queryParameters: extraQuery,
      );
    }

    throw UnsupportedError(
      'GcsArtifactService.getSignedUrl requires a signedUrlGenerator, '
      'serviceAccountJson / GOOGLE_APPLICATION_CREDENTIALS, or '
      'serviceAccountEmail with Google credentials.',
    );
  }

  Future<({String clientEmail, RsaPrivateKey privateKey})?>
  _resolveLocalServiceAccountKey(
    Map<String, Object?>? extraSigningOptions,
  ) async {
    final List<String?> candidates = <String?>[
      extraSigningOptions?['service_account_json'] as String?,
      _serviceAccountJson,
    ];
    final String? credPath =
        Platform.environment['GOOGLE_APPLICATION_CREDENTIALS']?.trim();
    if (credPath != null && credPath.isNotEmpty) {
      final File file = File(credPath);
      if (await file.exists()) {
        candidates.add(await file.readAsString());
      }
    }

    for (final String? rawJson in candidates) {
      if (rawJson == null || rawJson.trim().isEmpty) {
        continue;
      }
      final Object? decoded = jsonDecode(rawJson);
      if (decoded is! Map) {
        continue;
      }
      final String? type = decoded['type'] as String?;
      if (type != null && type != 'service_account') {
        continue;
      }
      final String? clientEmail = (decoded['client_email'] as String?)?.trim();
      final String? privateKeyPem = decoded['private_key'] as String?;
      if (clientEmail != null &&
          clientEmail.isNotEmpty &&
          privateKeyPem != null &&
          privateKeyPem.isNotEmpty) {
        return (
          clientEmail: clientEmail,
          privateKey: RsaPrivateKey.fromPem(privateKeyPem),
        );
      }
    }
    return null;
  }

  Future<String?> _resolveIamSignerEmail(
    Map<String, Object?>? extraSigningOptions,
  ) async {
    final List<String?> candidates = <String?>[
      extraSigningOptions?['service_account_email'] as String?,
      _serviceAccountEmail,
      Platform.environment['GOOGLE_SA_EMAIL'],
    ];
    for (final String? candidate in candidates) {
      final String? trimmed = candidate?.trim();
      if (trimmed != null && trimmed.isNotEmpty) {
        return trimmed;
      }
    }
    return _fetchMetadataServiceAccountEmail();
  }

  Future<String?> _fetchMetadataServiceAccountEmail() async {
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 1);
    try {
      final Uri uri = Uri.parse(
        'http://metadata.google.internal/computeMetadata/v1/instance/'
        'service-accounts/default/email',
      );
      final HttpClientRequest request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 1));
      request.headers.set('Metadata-Flavor', 'Google');
      final HttpClientResponse response = await request.close().timeout(
        const Duration(seconds: 1),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final String email = (await utf8.decoder.bind(response).join()).trim();
      return email.isEmpty ? null : email;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<String> _resolveIamAccessToken(
    Map<String, Object?>? extraSigningOptions,
  ) async {
    final String? explicit = (extraSigningOptions?['access_token'] as String?)
        ?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return explicit;
    }
    final GcsArtifactAuthHeadersProvider? authProvider = _authHeadersProvider;
    if (authProvider != null) {
      final Map<String, String> headers = await authProvider();
      final String? authHeader =
          headers[HttpHeaders.authorizationHeader] ?? headers['Authorization'];
      if (authHeader != null) {
        final String stripped = authHeader.replaceFirst(
          RegExp(r'^Bearer\s+', caseSensitive: false),
          '',
        ).trim();
        if (stripped.isNotEmpty) {
          return stripped;
        }
      }
    }
    return resolveDefaultGoogleAccessToken(
      scopes: const <String>['https://www.googleapis.com/auth/iam'],
    );
  }

  Future<List<int>> _signBlobViaIam({
    required String serviceAccountEmail,
    required String accessToken,
    required List<int> payloadBytes,
  }) async {
    final GcsArtifactHttpRequestProvider provider =
        _httpRequestProvider ?? _defaultGcsArtifactHttpRequestProvider;
    final Uri uri = _iamCredentialsBaseUri.resolve(
      '/v1/projects/-/serviceAccounts/'
      '${Uri.encodeComponent(serviceAccountEmail)}:signBlob',
    );
    final GcsArtifactHttpResponse response = await provider(
      GcsArtifactHttpRequest(
        method: 'POST',
        uri: uri,
        headers: <String, String>{
          HttpHeaders.authorizationHeader: 'Bearer $accessToken',
          HttpHeaders.contentTypeHeader: ContentType.json.mimeType,
        },
        bodyBytes: utf8.encode(
          jsonEncode(<String, Object?>{'payload': base64Encode(payloadBytes)}),
        ),
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(
        'IAM signBlob failed (${response.statusCode}): '
        '${utf8.decode(response.bodyBytes, allowMalformed: true)}',
      );
    }
    final Map<String, Object?> decoded = _decodeJsonObject(response.bodyBytes);
    final String? signedBlob = decoded['signedBlob'] as String?;
    if (signedBlob == null || signedBlob.isEmpty) {
      throw StateError('IAM signBlob response missing signedBlob.');
    }
    return base64Decode(signedBlob);
  }

  Future<List<Map<String, Object?>>> _listObjectItems({
    required String prefix,
  }) async {
    final List<Map<String, Object?>> collected = <Map<String, Object?>>[];
    String? pageToken;
    do {
      final GcsArtifactHttpResponse response = await _sendLiveRequest(
        method: 'GET',
        uri: _buildListObjectsUri(prefix: prefix, pageToken: pageToken),
      );
      if (response.statusCode == 404) {
        return const <Map<String, Object?>>[];
      }
      if (response.statusCode >= 400) {
        throw StateError(
          'GCS object list failed (${response.statusCode}) for prefix '
          '$prefix.',
        );
      }

      final Map<String, Object?> decoded = _decodeJsonObject(response.bodyBytes);
      final List<Object?> items = decoded['items'] is List
          ? List<Object?>.from(decoded['items'] as List)
          : const <Object?>[];
      for (final Object? item in items) {
        if (item is! Map) {
          continue;
        }
        final Map<String, Object?> map = item.map(
          (Object? key, Object? value) => MapEntry('$key', value),
        );
        final String? name = _asNullableString(map['name']);
        if (name == null || name.isEmpty) {
          continue;
        }
        collected.add(map);
      }
      pageToken = _asNullableString(decoded['nextPageToken']);
    } while (pageToken != null);
    collected.sort((Map<String, Object?> a, Map<String, Object?> b) {
      return ('${a['name'] ?? ''}').compareTo('${b['name'] ?? ''}');
    });
    return collected;
  }

  Future<List<String>> _listObjectNames({required String prefix}) async {
    final List<Map<String, Object?>> items = await _listObjectItems(
      prefix: prefix,
    );
    return items
        .map((Map<String, Object?> item) => '${item['name']}')
        .toList(growable: false);
  }

  Future<Map<String, Object?>?> _getObjectMetadata(String blobName) async {
    final GcsArtifactHttpResponse response = await _sendLiveRequest(
      method: 'GET',
      uri: _buildObjectMetadataUri(blobName),
    );
    if (response.statusCode == 404) {
      return null;
    }
    if (response.statusCode >= 400) {
      throw StateError(
        'GCS object metadata read failed (${response.statusCode}) for '
        'gs://$bucketName/$blobName.',
      );
    }
    return _decodeJsonObject(response.bodyBytes);
  }

  Future<GcsArtifactHttpResponse> _sendLiveRequest({
    required String method,
    required Uri uri,
    Map<String, String>? headers,
    List<int>? bodyBytes,
  }) async {
    final GcsArtifactHttpRequestProvider requestProvider =
        _httpRequestProvider ??
        (GcsArtifactHttpRequest request) =>
            Future<GcsArtifactHttpResponse>.error(
              StateError('Missing GCS HTTP request provider.'),
            );
    final GcsArtifactAuthHeadersProvider authProvider =
        _authHeadersProvider ??
        () => Future<Map<String, String>>.error(
          StateError('Missing GCS auth headers provider.'),
        );
    final Map<String, String> authHeaders = await authProvider();
    if (authHeaders.isEmpty) {
      throw StateError(
        'GcsArtifactService live mode requires non-empty auth headers.',
      );
    }

    return requestProvider(
      GcsArtifactHttpRequest(
        method: method,
        uri: uri,
        headers: <String, String>{...authHeaders, ...?headers},
        bodyBytes: bodyBytes,
      ),
    );
  }

  Uri _buildUploadObjectUri(String blobName, {int? ifGenerationMatch}) {
    return _buildUri(
      baseUri: _uploadApiBaseUri,
      pathSegments: <String>['b', bucketName, 'o'],
      queryParameters: <String, String>{
        'uploadType': 'media',
        'name': blobName,
        if (ifGenerationMatch != null) 'ifGenerationMatch': '$ifGenerationMatch',
      },
    );
  }

  Uri _buildListObjectsUri({required String prefix, String? pageToken}) {
    return _buildUri(
      baseUri: _apiBaseUri,
      pathSegments: <String>['storage', 'v1', 'b', bucketName, 'o'],
      queryParameters: <String, String>{
        'prefix': prefix,
        if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
      },
    );
  }

  Uri _buildObjectMetadataUri(String blobName) {
    return _buildUri(
      baseUri: _apiBaseUri,
      pathSegments: <String>['storage', 'v1', 'b', bucketName, 'o', blobName],
    );
  }

  Uri _buildObjectMediaUri(String blobName) {
    return _buildUri(
      baseUri: _apiBaseUri,
      pathSegments: <String>['storage', 'v1', 'b', bucketName, 'o', blobName],
      queryParameters: const <String, String>{'alt': 'media'},
    );
  }

  Uri _buildUri({
    required Uri baseUri,
    required List<String> pathSegments,
    Map<String, String>? queryParameters,
  }) {
    final String base = baseUri.toString().replaceFirst(RegExp(r'/+$'), '');
    final String path = pathSegments
        .where((String segment) => segment.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    final Uri uri = Uri.parse('$base/$path');
    if (queryParameters == null || queryParameters.isEmpty) {
      return uri;
    }
    return uri.replace(
      queryParameters: <String, String>{
        ...uri.queryParameters,
        ...queryParameters,
      },
    );
  }

  Map<String, String> _toGcsMetadata(Map<String, Object?>? customMetadata) {
    final Map<String, String> metadata = <String, String>{};
    if (customMetadata == null) {
      return metadata;
    }
    for (final MapEntry<String, Object?> entry in customMetadata.entries) {
      final String key = entry.key.trim();
      if (key.isEmpty || _internalMetadataKeys.contains(key)) {
        continue;
      }
      final Object? value = entry.value;
      if (value == null) {
        continue;
      }
      metadata[key] = '$value';
    }
    return metadata;
  }

  Map<String, Object?> _toArtifactCustomMetadata(Map<String, String> metadata) {
    final Map<String, Object?> custom = <String, Object?>{};
    for (final MapEntry<String, String> entry in metadata.entries) {
      if (_internalMetadataKeys.contains(entry.key)) {
        continue;
      }
      custom[entry.key] = entry.value;
    }
    return custom;
  }

  Map<String, String> _asStringMap(Object? value) {
    if (value is! Map) {
      return <String, String>{};
    }
    final Map<String, String> result = <String, String>{};
    value.forEach((Object? key, Object? item) {
      if (key == null || item == null) {
        return;
      }
      result['$key'] = '$item';
    });
    return result;
  }

  Map<String, Object?> _decodeJsonObject(List<int> bodyBytes) {
    if (bodyBytes.isEmpty) {
      return <String, Object?>{};
    }
    final String text = utf8.decode(bodyBytes, allowMalformed: true).trim();
    if (text.isEmpty) {
      return <String, Object?>{};
    }
    try {
      final Object? decoded = jsonDecode(text);
      if (decoded is! Map) {
        return <String, Object?>{};
      }
      return decoded.map(
        (Object? key, Object? value) => MapEntry('$key', value),
      );
    } on FormatException {
      return <String, Object?>{};
    }
  }

  String? _asNullableString(Object? value) {
    if (value == null) {
      return null;
    }
    final String asString = '$value';
    if (asString.isEmpty) {
      return null;
    }
    return asString;
  }

  double _resolveCreateTimeSeconds(Map<String, Object?> metadata) {
    final String? timeCreated = _asNullableString(metadata['timeCreated']);
    if (timeCreated == null) {
      return DateTime.now().millisecondsSinceEpoch / 1000;
    }
    final DateTime? parsed = DateTime.tryParse(timeCreated);
    if (parsed == null) {
      return DateTime.now().millisecondsSinceEpoch / 1000;
    }
    return parsed.toUtc().millisecondsSinceEpoch / 1000;
  }

  static String _normalizeBucketName(String value) {
    String bucketName = value.trim();
    if (bucketName.startsWith('gs://')) {
      bucketName = bucketName.substring('gs://'.length);
    }
    bucketName = bucketName.replaceFirst(RegExp(r'^/+'), '');
    bucketName = bucketName.replaceFirst(RegExp(r'/+$'), '');
    final int slashIndex = bucketName.indexOf('/');
    if (slashIndex >= 0) {
      bucketName = bucketName.substring(0, slashIndex);
    }
    if (bucketName.isEmpty) {
      throw ArgumentError('bucketName must not be empty.');
    }
    return bucketName;
  }

  static String _normalizeCanonicalFileUri(String value) {
    final String trimmed = value.trim();
    if (trimmed.isEmpty) {
      return trimmed;
    }
    final Uri? parsed = Uri.tryParse(trimmed);
    if (parsed == null || parsed.scheme.toLowerCase() != 'gs') {
      return trimmed;
    }
    final String host = parsed.host.trim();
    if (host.isEmpty) {
      return trimmed;
    }
    final List<String> normalizedSegments = parsed.pathSegments
        .where((String segment) => segment.isNotEmpty)
        .toList(growable: false);
    return Uri(
      scheme: 'gs',
      host: host,
      pathSegments: normalizedSegments,
    ).toString();
  }
}

class _GcsBlob {
  _GcsBlob({
    required this.data,
    required this.contentType,
    required this.createTime,
    required this.metadata,
    this.fileUri,
    this.displayName,
    this.isText = false,
  });

  final List<int> data;
  final String? contentType;
  final DateTime createTime;
  final Map<String, Object?> metadata;
  final String? fileUri;
  final String? displayName;
  final bool isText;
}

Future<GcsArtifactHttpResponse> _defaultGcsArtifactHttpRequestProvider(
  GcsArtifactHttpRequest request,
) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest rawRequest = await client.openUrl(
      request.method,
      request.uri,
    );
    request.headers.forEach(rawRequest.headers.set);
    if (request.bodyBytes.isNotEmpty) {
      rawRequest.add(request.bodyBytes);
    }

    final HttpClientResponse response = await rawRequest.close();
    final List<int> bodyBytes = await response.fold<List<int>>(<int>[], (
      List<int> previous,
      List<int> element,
    ) {
      previous.addAll(element);
      return previous;
    });
    final Map<String, String> headers = <String, String>{};
    response.headers.forEach((String name, List<String> values) {
      if (values.isNotEmpty) {
        headers[name] = values.join(',');
      }
    });

    return GcsArtifactHttpResponse(
      statusCode: response.statusCode,
      headers: headers,
      bodyBytes: bodyBytes,
    );
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, String>> _defaultGcsArtifactAuthHeadersProvider() async {
  final String token = await resolveDefaultGoogleAccessToken(
    scopes: const <String>[
      'https://www.googleapis.com/auth/devstorage.read_write',
    ],
  );
  return <String, String>{
    HttpHeaders.authorizationHeader: 'Bearer $token',
    HttpHeaders.acceptHeader: ContentType.json.mimeType,
    HttpHeaders.contentTypeHeader: ContentType.json.mimeType,
  };
}
