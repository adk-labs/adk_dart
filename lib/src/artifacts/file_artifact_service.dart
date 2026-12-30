/// Filesystem-backed artifact storage implementation.
library;

import 'dart:convert';
import 'dart:io';

import '../errors/input_validation_error.dart';
import '../types/content.dart';
import 'artifact_util.dart';
import 'base_artifact_service.dart';

const String _userNamespacePrefix = 'user:';
const String _metadataFilename = 'metadata.json';
const String _versionsDirname = 'versions';

final Set<String> _windowsInvalidNameChars = <String>{
  '<',
  '>',
  ':',
  '"',
  '|',
  '?',
  '*',
  for (int code = 1; code < 32; code += 1) String.fromCharCode(code),
};

const Set<String> _windowsReservedDeviceNames = <String>{
  'con',
  'prn',
  'aux',
  'nul',
  'com1',
  'com2',
  'com3',
  'com4',
  'com5',
  'com6',
  'com7',
  'com8',
  'com9',
  'lpt1',
  'lpt2',
  'lpt3',
  'lpt4',
  'lpt5',
  'lpt6',
  'lpt7',
  'lpt8',
  'lpt9',
};

/// Optional override for Windows path-character validation in tests.
bool? fileArtifactServiceIsWindowsForTest;

bool get _isWindows => fileArtifactServiceIsWindowsForTest ?? Platform.isWindows;

void _checkStorableOnWindows(String value, String fieldName) {
  if (!_isWindows) {
    return;
  }
  final Set<String> invalidChars = <String>{};
  for (int i = 0; i < value.length; i += 1) {
    final String ch = value[i];
    if (_windowsInvalidNameChars.contains(ch)) {
      invalidChars.add(ch);
    }
  }
  if (invalidChars.isNotEmpty) {
    final List<String> sortedInvalid = invalidChars.toList()..sort();
    throw InputValidationError(
      "$fieldName '$value' cannot be stored by FileArtifactService on "
      "Windows: it contains '${sortedInvalid.join()}', which Windows does not "
      'allow in file names.',
    );
  }
  for (final String component in value.replaceAll(r'\', '/').split('/')) {
    if (component.isEmpty || component == '.') {
      continue;
    }
    if (component.endsWith('.') || component.endsWith(' ')) {
      throw InputValidationError(
        "$fieldName '$value' cannot be stored by FileArtifactService on "
        "Windows: the part '$component' ends in a dot or space, which "
        'Windows drops, so it would be stored under another name.',
      );
    }
    final int dotIdx = component.indexOf('.');
    final String stem = dotIdx >= 0 ? component.substring(0, dotIdx) : component;
    final String device = stem.replaceFirst(RegExp(r' +$'), '').toLowerCase();
    if (_windowsReservedDeviceNames.contains(device)) {
      throw InputValidationError(
        "$fieldName '$value' cannot be stored by FileArtifactService on "
        "Windows: '$component' is a reserved device name.",
      );
    }
  }
}

bool _isReservedArtifactName(String name) {
  return name.replaceFirst(RegExp(r'[ .]+$'), '').toLowerCase() ==
      _metadataFilename;
}

List<Directory> _iterArtifactDirs(Directory root) {
  if (!root.existsSync()) {
    return <Directory>[];
  }

  final List<Directory> artifactDirs = <Directory>[];
  for (final FileSystemEntity entity in root.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is! Directory) {
      continue;
    }
    if (_listVersionsOnDisk(entity).isNotEmpty) {
      artifactDirs.add(entity);
    }
  }
  return artifactDirs;
}

bool _fileHasUserNamespace(String filename) {
  return filename.startsWith(_userNamespacePrefix);
}

String _stripUserNamespace(String filename) {
  if (_fileHasUserNamespace(filename)) {
    return filename.substring(_userNamespacePrefix.length);
  }
  return filename;
}

bool _isAbsolutePath(String value) {
  return value.startsWith('/') ||
      value.startsWith('\\') ||
      RegExp(r'^[A-Za-z]:').hasMatch(value);
}

List<String> _toPosixSegments(String value) {
  final String normalized = value.replaceAll('\\', '/');
  final List<String> raw = normalized.split('/');
  final List<String> segments = <String>[];
  for (final String segment in raw) {
    final String trimmed = segment.trim();
    if (trimmed.isEmpty || trimmed == '.') {
      continue;
    }
    if (trimmed == '..') {
      throw InputValidationError(
        "Artifact filename '$value' escapes storage directory.",
      );
    }
    segments.add(trimmed);
  }
  return segments;
}

/// Normalized artifact location under a resolved scope directory.
class _ResolvedArtifactPath {
  /// Creates a resolved artifact path record.
  _ResolvedArtifactPath({
    required this.artifactDir,
    required this.relativePath,
  });

  /// Directory that stores one artifact and its `versions` folder.
  final Directory artifactDir;

  /// Relative path under the scope root.
  final String relativePath;
}

_ResolvedArtifactPath _resolveScopedArtifactPath(
  Directory scopeRoot,
  String filename,
) {
  final String stripped = _stripUserNamespace(filename).trim();
  if (_isAbsolutePath(stripped)) {
    throw InputValidationError(
      "Absolute artifact filename '$filename' is not permitted.",
    );
  }

  final List<String> segments = _toPosixSegments(stripped);
  final List<String> safeSegments = segments.isEmpty
      ? <String>['artifact']
      : segments;

  String currentPath = scopeRoot.path;
  for (final String segment in safeSegments) {
    currentPath = _appendPath(currentPath, segment);
  }

  final Directory candidate = Directory(currentPath).absolute;
  final String scopePath = scopeRoot.absolute.uri.path;
  final String candidatePath = candidate.uri.path;
  if (!candidatePath.startsWith(scopePath)) {
    throw InputValidationError(
      "Artifact filename '$filename' escapes storage directory ${scopeRoot.path}.",
    );
  }

  return _ResolvedArtifactPath(
    artifactDir: candidate,
    relativePath: safeSegments.join('/'),
  );
}

bool _isUserScoped(String? sessionId, String filename) {
  return sessionId == null || _fileHasUserNamespace(filename);
}

/// Rejects [value] segments that could alter the constructed filesystem path.
///
/// Throws [InputValidationError] when [value] is empty or contains null bytes,
/// path separators, or traversal segments.
void _validatePathSegment(String value, String fieldName) {
  if (value.trim().isEmpty) {
    throw InputValidationError('$fieldName must not be empty.');
  }
  if (value.contains('\x00')) {
    throw InputValidationError('$fieldName must not contain null bytes.');
  }
  if (value.contains('/') || value.contains(r'\')) {
    throw InputValidationError(
      "$fieldName '$value' must not contain path separators.",
    );
  }
  if (value == '.' || value == '..') {
    throw InputValidationError(
      "$fieldName '$value' must not contain traversal segments.",
    );
  }
}

Directory _userArtifactsDir(Directory baseRoot) {
  return Directory(_appendPath(baseRoot.path, 'artifacts'));
}

Directory _sessionArtifactsDir(Directory baseRoot, String sessionId) {
  _validatePathSegment(sessionId, 'session_id');
  return Directory(
    _appendPath(
      _appendPath(_appendPath(baseRoot.path, 'sessions'), sessionId),
      'artifacts',
    ),
  );
}

Directory _versionsDir(Directory artifactDir) {
  return Directory(_appendPath(artifactDir.path, _versionsDirname));
}

void _pruneEmptyDirs(Directory leaf, Directory stopAt) {
  final String stopPath = stopAt.absolute.uri.path;
  Directory current = leaf.absolute;
  while (current.uri.path != stopPath &&
      current.uri.path.startsWith(stopPath)) {
    try {
      if (current.listSync().isNotEmpty) {
        return;
      }
      current.deleteSync();
    } on Object {
      return;
    }
    current = current.parent;
  }
}

File _metadataPath(Directory artifactDir, int version) {
  return File(
    _appendPath(
      _appendPath(_versionsDir(artifactDir).path, '$version'),
      'metadata.json',
    ),
  );
}

List<int> _listVersionsOnDisk(Directory artifactDir) {
  final Directory versionsDir = _versionsDir(artifactDir);
  if (!versionsDir.existsSync()) {
    return <int>[];
  }

  final List<int> versions = <int>[];
  for (final FileSystemEntity entity in versionsDir.listSync()) {
    if (entity is! Directory) {
      continue;
    }
    final int? parsed = int.tryParse(
      entity.uri.pathSegments.lastWhere(
        (String segment) => segment.isNotEmpty,
        orElse: () => '',
      ),
    );
    if (parsed != null) {
      versions.add(parsed);
    }
  }
  versions.sort();
  return versions;
}

String _appendPath(String base, String segment) {
  if (base.endsWith(Platform.pathSeparator)) {
    return '$base$segment';
  }
  return '$base${Platform.pathSeparator}$segment';
}

String? _relativePosixPath(Directory root, Directory child) {
  final String rootPath = root.absolute.uri.path;
  final String childPath = child.absolute.uri.path;
  if (!childPath.startsWith(rootPath)) {
    return null;
  }

  String relative = childPath.substring(rootPath.length);
  if (relative.startsWith('/')) {
    relative = relative.substring(1);
  }
  if (relative.endsWith('/')) {
    relative = relative.substring(0, relative.length - 1);
  }
  return relative;
}

/// On-disk metadata stored per artifact version.
class _FileArtifactMetadata {
  /// Creates file artifact metadata.
  _FileArtifactMetadata({
    required this.fileName,
    required this.version,
    required this.canonicalUri,
    required this.customMetadata,
    this.createTime,
    this.mimeType,
    this.displayName,
    this.fileUri,
  });

  /// Original logical filename provided to the service.
  final String fileName;

  /// Artifact version number.
  final int version;

  /// Canonical payload URI for this artifact version.
  final String canonicalUri;

  /// Creation timestamp in seconds since epoch.
  final double? createTime;

  /// MIME type when content is binary.
  final String? mimeType;

  /// User-facing filename from `inlineData.displayName` when persisted.
  final String? displayName;

  /// External or `artifact://` URI stored for a `fileData` artifact.
  final String? fileUri;

  /// Caller-provided metadata payload.
  final Map<String, Object?> customMetadata;

  /// Serializes this metadata object to camelCase JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'fileName': fileName,
      'version': version,
      'canonicalUri': canonicalUri,
      'customMetadata': customMetadata,
      if (createTime != null) 'createTime': createTime,
      if (mimeType != null) 'mimeType': mimeType,
      if (displayName != null) 'displayName': displayName,
      if (fileUri != null) 'fileUri': fileUri,
    };
  }

  /// Parses metadata from a JSON string, returning `null` on parse errors.
  ///
  /// Accepts both camelCase and legacy snake_case keys.
  static _FileArtifactMetadata? fromJsonString(String jsonString) {
    try {
      final Object? decoded = jsonDecode(jsonString);
      if (decoded is! Map) {
        return null;
      }
      final Object? rawCreateTime =
          decoded['createTime'] ?? decoded['create_time'];
      final Object? rawCustomMetadata =
          decoded['customMetadata'] ?? decoded['custom_metadata'];
      return _FileArtifactMetadata(
        fileName: '${decoded['fileName'] ?? decoded['file_name'] ?? ''}',
        version: decoded['version'] is num
            ? (decoded['version'] as num).toInt()
            : int.tryParse('${decoded['version']}') ?? 0,
        canonicalUri:
            '${decoded['canonicalUri'] ?? decoded['canonical_uri'] ?? ''}',
        createTime: rawCreateTime is num ? rawCreateTime.toDouble() : null,
        mimeType: (decoded['mimeType'] ?? decoded['mime_type']) as String?,
        displayName:
            (decoded['displayName'] ?? decoded['display_name']) as String?,
        fileUri: (decoded['fileUri'] ?? decoded['file_uri']) as String?,
        customMetadata: rawCustomMetadata is Map
            ? rawCustomMetadata.map(
                (Object? key, Object? value) => MapEntry('$key', value),
              )
            : <String, Object?>{},
      );
    } catch (_) {
      return null;
    }
  }
}

void _writeMetadata(
  File path, {
  required String filename,
  required String? mimeType,
  required int version,
  required String canonicalUri,
  required Map<String, Object?> customMetadata,
  String? displayName,
  String? fileUri,
}) {
  final _FileArtifactMetadata metadata = _FileArtifactMetadata(
    fileName: filename,
    mimeType: mimeType,
    displayName: displayName,
    fileUri: fileUri,
    version: version,
    canonicalUri: canonicalUri,
    createTime: DateTime.now().millisecondsSinceEpoch / 1000,
    customMetadata: customMetadata,
  );
  path.writeAsStringSync(jsonEncode(metadata.toJson()));
}

_FileArtifactMetadata? _readMetadata(File path) {
  if (!path.existsSync()) {
    return null;
  }
  try {
    return _FileArtifactMetadata.fromJsonString(
      path.readAsStringSync(encoding: utf8),
    );
  } on Object {
    return null;
  }
}

/// File-system-backed artifact service for persisting session artifacts.
class FileArtifactService extends BaseArtifactService {
  /// Creates a file artifact service rooted at [rootDir].
  FileArtifactService(Object rootDir)
    : rootDir = Directory('$rootDir').absolute {
    this.rootDir.createSync(recursive: true);
  }

  /// Absolute root directory used for artifact storage.
  final Directory rootDir;

  Directory _baseRoot(String appName, String userId) {
    validatePathSegment(appName, 'app_name');
    validatePathSegment(userId, 'user_id');
    return Directory(
      _appendPath(
        _appendPath(
          _appendPath(_appendPath(rootDir.path, 'apps'), appName),
          'users',
        ),
        userId,
      ),
    );
  }

  Directory _scopeRoot(
    String appName,
    String userId,
    String? sessionId,
    String filename,
  ) {
    final Directory base = _baseRoot(appName, userId);
    if (_isUserScoped(sessionId, filename)) {
      return _userArtifactsDir(base);
    }
    if (sessionId == null || sessionId.isEmpty) {
      throw InputValidationError(
        'Session ID must be provided for session-scoped artifacts.',
      );
    }
    return _sessionArtifactsDir(base, sessionId);
  }

  _ResolvedArtifactPath _artifactPath(
    String appName,
    String userId,
    String? sessionId,
    String filename,
  ) {
    final Directory scopeRoot = _scopeRoot(
      appName,
      userId,
      sessionId,
      filename,
    );
    return _resolveScopedArtifactPath(scopeRoot, filename);
  }

  String _canonicalUri(
    String appName,
    String userId,
    String? sessionId,
    String filename,
    int version,
  ) {
    final _ResolvedArtifactPath artifactPath = _artifactPath(
      appName,
      userId,
      sessionId,
      filename,
    );
    final String storedFilename = artifactPath.artifactDir.uri.pathSegments
        .where((String segment) => segment.isNotEmpty)
        .last;
    final File payload = File(
      _appendPath(
        _appendPath(_versionsDir(artifactPath.artifactDir).path, '$version'),
        storedFilename,
      ),
    );
    return payload.absolute.uri.toString();
  }

  _FileArtifactMetadata? _latestMetadata(Directory artifactDir) {
    final List<int> versions = _listVersionsOnDisk(artifactDir);
    if (versions.isEmpty) {
      return null;
    }
    return _readMetadata(_metadataPath(artifactDir, versions.last));
  }

  /// Saves [artifact] as a new version and returns the created version number.
  @override
  Future<int> saveArtifact({
    required String appName,
    required String userId,
    required String filename,
    required Part artifact,
    String? sessionId,
    Map<String, Object?>? customMetadata,
  }) async {
    final _ResolvedArtifactPath artifactPath = _artifactPath(
      appName,
      userId,
      sessionId,
      filename,
    );
    final Directory artifactDir = artifactPath.artifactDir;
    final List<String> relativeParts = artifactPath.relativePath.split('/');
    final String storedFilename = relativeParts.last;
    if (_isReservedArtifactName(storedFilename)) {
      throw InputValidationError(
        "Artifact filename '$filename' is reserved: an artifact may not be "
        "named '$_metadataFilename' (in any casing).",
      );
    }
    if (relativeParts.any(
      (String part) =>
          part.replaceFirst(RegExp(r'[ .]+$'), '').toLowerCase() ==
          _versionsDirname,
    )) {
      throw InputValidationError(
        "Artifact filename '$filename' is reserved: an artifact path may not "
        "contain a '$_versionsDirname' component (in any casing).",
      );
    }
    _checkStorableOnWindows(appName, 'app_name');
    _checkStorableOnWindows(userId, 'user_id');
    if (sessionId != null && !_fileHasUserNamespace(filename)) {
      _checkStorableOnWindows(sessionId, 'session_id');
    }
    _checkStorableOnWindows(_stripUserNamespace(filename).trim(), 'filename');
    artifactDir.createSync(recursive: true);

    final Directory versionsDir = _versionsDir(artifactDir);
    versionsDir.createSync(recursive: true);

    int nextVersion;
    late Directory stagingDir;
    late Directory versionDir;

    final List<int> versions = _listVersionsOnDisk(artifactDir);
    int candidate = versions.isEmpty ? 0 : (versions.last + 1);

    while (true) {
      versionDir = Directory(_appendPath(versionsDir.path, '$candidate'));
      stagingDir = Directory(
        _appendPath(versionsDir.path, '.$candidate.pending'),
      );
      if (!versionDir.existsSync() && !stagingDir.existsSync()) {
        try {
          stagingDir.createSync(recursive: false);
          nextVersion = candidate;
          break;
        } catch (_) {
          // Concurrent conflict, increment candidate and try next
        }
      }
      candidate += 1;
    }

    final File contentPath = File(_appendPath(stagingDir.path, storedFilename));

    try {
      String? mimeType;
      String? displayName;
      String? fileUri;
      if (artifact.inlineData != null) {
        contentPath.writeAsBytesSync(artifact.inlineData!.data);
        mimeType = artifact.inlineData!.mimeType.isEmpty
            ? 'application/octet-stream'
            : artifact.inlineData!.mimeType;
        displayName = artifact.inlineData!.displayName;
      } else if (artifact.text != null) {
        contentPath.writeAsBytesSync(utf8.encode(artifact.text!));
      } else if (artifact.fileData != null) {
        final FileData fileData = artifact.fileData!;
        if (fileData.fileUri.trim().isEmpty) {
          throw InputValidationError(
            'Artifact file_data must have a file_uri.',
          );
        }
        if (isArtifactRef(artifact)) {
          final ParsedArtifactUri? parsedUri = parseArtifactUri(
            fileData.fileUri,
          );
          if (parsedUri == null) {
            throw InputValidationError(
              'Invalid artifact reference URI: ${fileData.fileUri}',
            );
          }
          validateArtifactReferenceScope(
            appName: appName,
            userId: userId,
            sessionId: sessionId,
            parsedUri: parsedUri,
          );
        }
        contentPath.writeAsBytesSync(const <int>[]);
        mimeType = fileData.mimeType;
        displayName = fileData.displayName;
        fileUri = fileData.fileUri;
      } else {
        throw InputValidationError(
          'Artifact must have inline_data, text, or file_data content.',
        );
      }

      final String canonicalUri = _canonicalUri(
        appName,
        userId,
        sessionId,
        filename,
        nextVersion,
      );
      _writeMetadata(
        File(_appendPath(stagingDir.path, _metadataFilename)),
        filename: filename,
        mimeType: mimeType,
        displayName: displayName,
        fileUri: fileUri,
        version: nextVersion,
        canonicalUri: canonicalUri,
        customMetadata: customMetadata ?? <String, Object?>{},
      );

      stagingDir.renameSync(versionDir.path);
    } catch (_) {
      try {
        if (stagingDir.existsSync()) {
          stagingDir.deleteSync(recursive: true);
        }
      } catch (_) {}
      rethrow;
    }

    return nextVersion;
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
  }) {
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
    final _ResolvedArtifactPath artifactPath = _artifactPath(
      appName,
      userId,
      sessionId,
      filename,
    );
    final Directory artifactDir = artifactPath.artifactDir;
    if (!artifactDir.existsSync()) {
      return null;
    }

    final List<int> versions = _listVersionsOnDisk(artifactDir);
    if (versions.isEmpty) {
      return null;
    }

    final int versionToLoad;
    if (version == null) {
      versionToLoad = versions.last;
    } else {
      if (!versions.contains(version)) {
        return null;
      }
      versionToLoad = version;
    }

    final Directory versionDir = Directory(
      _appendPath(_versionsDir(artifactDir).path, '$versionToLoad'),
    );
    final _FileArtifactMetadata? metadata = _readMetadata(
      _metadataPath(artifactDir, versionToLoad),
    );
    final String? mimeType = metadata?.mimeType;

    final String storedFilename = artifactDir.uri.pathSegments
        .where((String segment) => segment.isNotEmpty)
        .last;
    final File contentPath = File(_appendPath(versionDir.path, storedFilename));

    if (metadata != null &&
        metadata.fileUri != null &&
        metadata.fileUri!.isNotEmpty) {
      final String storedUri = metadata.fileUri!;
      if (storedUri.startsWith('artifact://')) {
        final ParsedArtifactUri parsedUri = resolveArtifactReference(
          fileUri: storedUri,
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
      return Part.fromFileData(
        fileUri: storedUri,
        mimeType: mimeType,
        displayName: metadata.displayName,
      );
    }

    if (!contentPath.existsSync()) {
      return null;
    }

    if (mimeType != null && mimeType.isNotEmpty) {
      try {
        final Part loaded = Part.fromInlineData(
          mimeType: mimeType,
          data: contentPath.readAsBytesSync(),
          displayName: metadata?.displayName,
        );
        if (isRewindTombstone(loaded)) {
          return null;
        }
        return loaded;
      } on Object {
        return null;
      }
    }

    try {
      return Part.text(utf8.decode(contentPath.readAsBytesSync()));
    } on Object {
      return null;
    }
  }

  /// Lists artifact keys available to [userId] and optional [sessionId].
  @override
  Future<List<String>> listArtifactKeys({
    required String appName,
    required String userId,
    String? sessionId,
  }) async {
    final Set<String> filenames = <String>{};
    final Directory baseRoot = _baseRoot(appName, userId);

    if (sessionId != null && sessionId.isNotEmpty) {
      final Directory sessionRoot = _sessionArtifactsDir(baseRoot, sessionId);
      for (final Directory artifactDir in _iterArtifactDirs(sessionRoot)) {
        final _FileArtifactMetadata? metadata = _latestMetadata(artifactDir);
        if (metadata != null && metadata.fileName.isNotEmpty) {
          filenames.add(metadata.fileName);
          continue;
        }
        final String? relative = _relativePosixPath(sessionRoot, artifactDir);
        if (relative != null && relative.isNotEmpty) {
          filenames.add(relative);
        }
      }
    }

    final Directory userRoot = _userArtifactsDir(baseRoot);
    for (final Directory artifactDir in _iterArtifactDirs(userRoot)) {
      final _FileArtifactMetadata? metadata = _latestMetadata(artifactDir);
      if (metadata != null && metadata.fileName.isNotEmpty) {
        filenames.add(metadata.fileName);
        continue;
      }
      final String? relative = _relativePosixPath(userRoot, artifactDir);
      if (relative != null && relative.isNotEmpty) {
        filenames.add('user:$relative');
      }
    }

    final List<String> sorted = filenames.toList()..sort();
    return sorted;
  }

  /// Deletes all stored versions for [filename] when present.
  @override
  Future<void> deleteArtifact({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    final Directory artifactDir = _artifactPath(
      appName,
      userId,
      sessionId,
      filename,
    ).artifactDir;
    final Directory versionsDir = _versionsDir(artifactDir);
    if (!versionsDir.existsSync()) {
      return;
    }
    _deleteDirTreeToleratingMissing(versionsDir);
    final Directory scopeRoot = _scopeRoot(
      appName,
      userId,
      sessionId,
      filename,
    );
    _pruneEmptyDirs(artifactDir, scopeRoot);
  }

  /// Lists available version numbers for [filename].
  @override
  Future<List<int>> listVersions({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    final Directory artifactDir = _artifactPath(
      appName,
      userId,
      sessionId,
      filename,
    ).artifactDir;
    return _listVersionsOnDisk(artifactDir);
  }

  /// Lists full version metadata records for [filename].
  @override
  Future<List<ArtifactVersion>> listArtifactVersions({
    required String appName,
    required String userId,
    required String filename,
    String? sessionId,
  }) async {
    final Directory artifactDir = _artifactPath(
      appName,
      userId,
      sessionId,
      filename,
    ).artifactDir;
    final List<int> versions = _listVersionsOnDisk(artifactDir);

    final List<ArtifactVersion> result = <ArtifactVersion>[];
    for (final int version in versions) {
      final _FileArtifactMetadata? metadata = _readMetadata(
        _metadataPath(artifactDir, version),
      );
      result.add(
        _buildArtifactVersion(
          appName: appName,
          userId: userId,
          sessionId: sessionId,
          filename: filename,
          version: version,
          metadata: metadata,
        ),
      );
    }
    return result;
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
    final Directory artifactDir = _artifactPath(
      appName,
      userId,
      sessionId,
      filename,
    ).artifactDir;
    final List<int> versions = _listVersionsOnDisk(artifactDir);
    if (versions.isEmpty) {
      return null;
    }

    final int versionToRead;
    if (version == null) {
      versionToRead = versions.last;
    } else {
      if (!versions.contains(version)) {
        return null;
      }
      versionToRead = version;
    }

    final _FileArtifactMetadata? metadata = _readMetadata(
      _metadataPath(artifactDir, versionToRead),
    );
    return _buildArtifactVersion(
      appName: appName,
      userId: userId,
      sessionId: sessionId,
      filename: filename,
      version: versionToRead,
      metadata: metadata,
    );
  }

  /// Builds an [ArtifactVersion] from filesystem data and optional [metadata].
  ArtifactVersion _buildArtifactVersion({
    required String appName,
    required String userId,
    required String? sessionId,
    required String filename,
    required int version,
    required _FileArtifactMetadata? metadata,
  }) {
    final String canonicalUri = _canonicalUri(
      appName,
      userId,
      sessionId,
      filename,
      version,
    );
    final Map<String, Object?> customMetadata = Map<String, Object?>.from(
      metadata?.customMetadata ?? <String, Object?>{},
    );
    final String? mimeType = metadata?.mimeType;

    final Directory artifactDir = _artifactPath(
      appName,
      userId,
      sessionId,
      filename,
    ).artifactDir;
    final String storedFilename = artifactDir.uri.pathSegments
        .where((String segment) => segment.isNotEmpty)
        .last;
    final File payload = File(
      _appendPath(
        _appendPath(_versionsDir(artifactDir).path, '$version'),
        storedFilename,
      ),
    );
    final double createTime =
        metadata?.createTime ??
        (payload.existsSync()
            ? payload.statSync().changed.millisecondsSinceEpoch / 1000
            : DateTime.now().millisecondsSinceEpoch / 1000);

    return ArtifactVersion(
      version: version,
      canonicalUri: canonicalUri,
      customMetadata: customMetadata,
      createTime: createTime,
      mimeType: mimeType,
    );
  }
}

bool _isNotFoundFsError(FileSystemException error) {
  if (error is PathNotFoundException) {
    return true;
  }
  final int? code = error.osError?.errorCode;
  if (code == 2) {
    return true;
  }
  return Platform.isWindows && code == 3;
}

void _deleteDirTreeToleratingMissing(Directory dir) {
  final List<FileSystemEntity> entries;
  try {
    entries = dir.listSync(followLinks: false);
  } on FileSystemException catch (error) {
    if (_isNotFoundFsError(error)) {
      return;
    }
    rethrow;
  }

  for (final FileSystemEntity entity in entries) {
    if (entity is Directory) {
      _deleteDirTreeToleratingMissing(entity);
    } else {
      try {
        entity.deleteSync();
      } on FileSystemException catch (error) {
        if (!_isNotFoundFsError(error)) {
          rethrow;
        }
      }
    }
  }

  try {
    dir.deleteSync();
  } on FileSystemException catch (error) {
    if (!_isNotFoundFsError(error)) {
      rethrow;
    }
  }
}

/// On-disk metadata model for a single version of a file-backed artifact.
class FileArtifactVersion extends ArtifactVersion {
  /// Creates a [FileArtifactVersion].
  FileArtifactVersion({
    required super.version,
    required super.canonicalUri,
    this.fileName = '',
    this.displayName,
    this.fileUri,
    super.customMetadata,
    super.createTime,
    super.mimeType,
  });

  /// Original filename supplied by the caller.
  final String fileName;

  /// User-facing filename from `inlineData.displayName` when persisted.
  final String? displayName;

  /// External or `artifact://` URI stored for a `fileData` artifact.
  final String? fileUri;
}
