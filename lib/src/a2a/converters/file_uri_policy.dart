/// Policy controlling which A2A file URIs may reach the model.
library;

import 'dart:convert';

/// Action converters take when an A2A file part URI is not admitted.
enum DisallowedAction {
  /// Replace the disallowed file part with a sanitized text placeholder.
  placeholder('placeholder'),

  /// Drop the disallowed file part silently.
  drop('drop'),

  /// Throw [DisallowedFileUriError] when a disallowed file URI is encountered.
  reject('reject');

  const DisallowedAction(this.value);

  /// String identifier matching upstream A2A policy action values.
  final String value;
}

/// File reference received over A2A, passed to policy checks.
class FileUriContext {
  /// Creates a file URI context for policy evaluation.
  const FileUriContext({required this.uri, this.mimeType, this.name});

  /// File URI string received in the A2A part.
  final String uri;

  /// Optional MIME type associated with the file reference.
  final String? mimeType;

  /// Optional display name associated with the file reference.
  final String? name;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is FileUriContext &&
        other.uri == uri &&
        other.mimeType == mimeType &&
        other.name == name;
  }

  @override
  int get hashCode => Object.hash(uri, mimeType, name);

  @override
  String toString() =>
      'FileUriContext(uri: $uri, mimeType: $mimeType, name: $name)';
}

/// Exception thrown when a [DisallowedAction.reject] policy meets a disallowed URI.
class DisallowedFileUriError implements Exception {
  /// Creates a disallowed file URI error.
  DisallowedFileUriError([
    this.message = 'A2A file URI is not allowed by the file URI policy',
  ]);

  /// Human-readable error message.
  final String message;

  @override
  String toString() => message;
}

const Set<String> _deniedSchemes = <String>{
  'file',
  'data',
  'javascript',
  'ftp',
  'jar',
};

const Set<String> _deniedHosts = <String>{
  'localhost',
  'metadata',
  'metadata.goog',
  'metadata.google',
  'metadata.google.internal',
};

const List<String> _deniedEncodings = <String>['%2e', '%2f', '%5c'];
const List<String> _deniedHttpEncodings = <String>['%2e', '%5c'];
final RegExp _segmentSuffixRe = RegExp(r'[;?#]');
final RegExp _schemeRe = RegExp(r'^[a-z][a-z0-9+.-]*$');
final RegExp _filesApiNameRe = RegExp(r'^files/[a-z0-9-]{1,64}$');
final RegExp _openAiFileIdRe = RegExp(
  r'^(?:file|assistant)-[A-Za-z0-9_-]{1,64}$',
);
final RegExp _gcsBucketRe = RegExp(r'^[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]$');
final RegExp _hostAndPortRe = RegExp(r'^([a-z0-9._-]+)(?::([0-9]{1,5}))?$');
const String _illegalPathChars = ' "<>[]^`{|}';

bool _isHexDigit(int codeUnit) {
  return (codeUnit >= 0x30 && codeUnit <= 0x39) ||
      (codeUnit >= 0x41 && codeUnit <= 0x46) ||
      (codeUnit >= 0x61 && codeUnit <= 0x66);
}

bool _isAscii(String value) {
  for (int i = 0; i < value.length; i += 1) {
    if (value.codeUnitAt(i) >= 0x80) {
      return false;
    }
  }
  return true;
}

bool _hasControlChars(String value) {
  for (int i = 0; i < value.length; i += 1) {
    final int code = value.codeUnitAt(i);
    if (code < 0x20 || code == 0x7F) {
      return true;
    }
  }
  return false;
}

String _encodePathChars(String path) {
  final StringBuffer out = StringBuffer();
  final int n = path.length;
  for (int i = 0; i < n; i += 1) {
    final String ch = path[i];
    final bool isEscape =
        ch == '%' &&
        i + 2 < n &&
        _isHexDigit(path.codeUnitAt(i + 1)) &&
        _isHexDigit(path.codeUnitAt(i + 2));
    if (_illegalPathChars.contains(ch) || (ch == '%' && !isEscape)) {
      out.write('%${ch.codeUnitAt(0).toRadixString(16).toUpperCase().padLeft(2, '0')}');
    } else {
      out.write(ch);
    }
  }
  return out.toString();
}

String _unquoteBytesAware(String input) {
  if (!input.contains('%')) {
    return input;
  }
  final StringBuffer out = StringBuffer();
  final List<int> pendingBytes = <int>[];
  void flushBytes() {
    if (pendingBytes.isNotEmpty) {
      out.write(utf8.decode(pendingBytes, allowMalformed: true));
      pendingBytes.clear();
    }
  }

  for (int i = 0; i < input.length; i += 1) {
    if (input.codeUnitAt(i) == 0x25 &&
        i + 2 < input.length &&
        _isHexDigit(input.codeUnitAt(i + 1)) &&
        _isHexDigit(input.codeUnitAt(i + 2))) {
      pendingBytes.add(int.parse(input.substring(i + 1, i + 3), radix: 16));
      i += 2;
    } else {
      flushBytes();
      out.writeCharCode(input.codeUnitAt(i));
    }
  }
  flushBytes();
  return out.toString();
}

bool _isDeniedAuthority(String scheme, String authority) {
  if (authority.isEmpty || !_isAscii(authority)) {
    return true;
  }
  String host = authority.toLowerCase();
  if (scheme == 'gs') {
    return !_gcsBucketRe.hasMatch(host);
  }

  final RegExpMatch? match = _hostAndPortRe.firstMatch(host);
  if (match == null) {
    return true;
  }
  host = match.group(1)!;
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  final String? portStr = match.group(2);
  if (portStr != null) {
    final int port = int.parse(portStr);
    if (port < 1 || port > 65535) {
      return true;
    }
  }
  if (host.isEmpty ||
      _deniedHosts.contains(host) ||
      host.endsWith('.localhost')) {
    return true;
  }
  final int dotIdx = host.lastIndexOf('.');
  final String lastLabel = dotIdx == -1 ? host : host.substring(dotIdx + 1);
  final bool allDigits =
      lastLabel.isNotEmpty &&
      lastLabel.codeUnits.every((int c) => c >= 0x30 && c <= 0x39);
  return allDigits || lastLabel.startsWith('0x');
}

bool _hasDeniedPathLayer(String path, List<String> deniedEncodings) {
  if (path.contains('//') || path.contains('\\')) {
    return true;
  }
  if (_hasControlChars(path)) {
    return true;
  }
  final String lower = path.toLowerCase();
  for (final String enc in deniedEncodings) {
    if (lower.contains(enc)) {
      return true;
    }
  }
  for (final String segment in path.split('/')) {
    final String bare = segment.split(_segmentSuffixRe).first;
    if (bare == '.' || bare == '..') {
      return true;
    }
  }
  return false;
}

bool _isDeniedPath(String scheme, String rawPath) {
  final List<String> rawEncodings = (scheme == 'http' || scheme == 'https')
      ? _deniedHttpEncodings
      : _deniedEncodings;
  String current = rawPath;
  for (int depth = 0; depth < 4; depth += 1) {
    final List<String> encodings = depth == 0 ? rawEncodings : _deniedEncodings;
    if (_hasDeniedPathLayer(current, encodings)) {
      return true;
    }
    final String decoded = _unquoteBytesAware(current);
    if (decoded == current) {
      return false;
    }
    current = decoded;
  }
  return _hasDeniedPathLayer(current, _deniedEncodings) ||
      _unquoteBytesAware(current) != current;
}

class _ParsedUri {
  const _ParsedUri({
    required this.scheme,
    required this.authority,
    required this.rawPath,
    required this.hasQueryOrFragment,
  });

  final String scheme;
  final String authority;
  final String rawPath;
  final bool hasQueryOrFragment;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is _ParsedUri &&
        other.scheme == scheme &&
        other.authority == authority &&
        other.rawPath == rawPath &&
        other.hasQueryOrFragment == hasQueryOrFragment;
  }

  @override
  int get hashCode =>
      Object.hash(scheme, authority, rawPath, hasQueryOrFragment);
}

_ParsedUri? _parseSafe(String? raw) {
  if (raw == null || raw.isEmpty || _hasControlChars(raw)) {
    return null;
  }
  final int sep = raw.indexOf('://');
  if (sep <= 0) {
    return null;
  }
  final String rawScheme = raw.substring(0, sep);
  if (!_isAscii(rawScheme)) {
    return null;
  }
  final String scheme = rawScheme.toLowerCase();
  if (!_schemeRe.hasMatch(scheme) || _deniedSchemes.contains(scheme)) {
    return null;
  }

  final String rest = raw.substring(sep + 3);
  final String authority;
  final String encodedPath;
  final bool hasQueryOrFragment;

  if (scheme == 'gs') {
    // GCS treats '?' and '#' as literal object-name characters, not delimiters.
    final int slash = rest.indexOf('/');
    final String rawPath;
    if (slash == -1) {
      authority = rest;
      rawPath = '';
    } else {
      authority = rest.substring(0, slash);
      rawPath = rest.substring(slash);
    }
    hasQueryOrFragment = rawPath.contains('?') || rawPath.contains('#');
    encodedPath = _encodePathChars(rawPath);
  } else {
    int authEnd = -1;
    for (int i = 0; i < rest.length; i += 1) {
      final int ch = rest.codeUnitAt(i);
      if (ch == 0x2F /* / */ || ch == 0x3F /* ? */ || ch == 0x23 /* # */) {
        authEnd = i;
        break;
      }
    }
    authority = authEnd == -1 ? rest : rest.substring(0, authEnd);
    final String afterAuth = authEnd == -1 ? '' : rest.substring(authEnd);
    int qfIndex = -1;
    for (int i = 0; i < afterAuth.length; i += 1) {
      final int ch = afterAuth.codeUnitAt(i);
      if (ch == 0x3F /* ? */ || ch == 0x23 /* # */) {
        qfIndex = i;
        break;
      }
    }
    final String rawPath = qfIndex == -1
        ? afterAuth
        : afterAuth.substring(0, qfIndex);
    encodedPath = _encodePathChars(rawPath);
    hasQueryOrFragment = rest.contains('?') || rest.contains('#');
  }

  if (_isDeniedAuthority(scheme, authority)) {
    return null;
  }
  if (_isDeniedPath(scheme, encodedPath)) {
    return null;
  }

  return _ParsedUri(
    scheme: scheme,
    authority: authority.toLowerCase(),
    rawPath: encodedPath,
    hasQueryOrFragment: hasQueryOrFragment,
  );
}

bool _isUnder(_ParsedUri uri, _ParsedUri prefix) {
  return uri.scheme == prefix.scheme &&
      uri.authority == prefix.authority &&
      uri.rawPath.startsWith(prefix.rawPath);
}

bool _isProviderFileId(String uri) {
  return _filesApiNameRe.hasMatch(uri) || _openAiFileIdRe.hasMatch(uri);
}

/// Decides which file URIs received over A2A may reach the model.
///
/// Model backends fetch file URIs with the agent's credentials, so a URI
/// chosen by a caller or remote agent can read anything the agent can access.
/// A policy built with no arguments admits no URIs and replaces each with a
/// text placeholder.
class FileUriPolicy {
  /// Creates a file URI policy from optional [allowedPrefixes] and [predicate].
  factory FileUriPolicy({
    Iterable<String> allowedPrefixes = const <String>[],
    bool Function(FileUriContext context)? predicate,
    DisallowedAction onDisallowed = DisallowedAction.placeholder,
  }) {
    final List<_ParsedUri> parsedPrefixes = <_ParsedUri>[];
    for (final String prefix in allowedPrefixes) {
      final _ParsedUri? parsed = _parseSafe(prefix);
      if (parsed == null ||
          parsed.hasQueryOrFragment ||
          !parsed.rawPath.endsWith('/')) {
        throw ArgumentError(
          'Allowed file URI prefix must be an absolute URI with an '
          'authority, no query or fragment, and a path ending in "/"',
        );
      }
      parsedPrefixes.add(parsed);
    }
    return FileUriPolicy._(
      allowAll: false,
      allowedPrefixes: List<_ParsedUri>.unmodifiable(parsedPrefixes),
      predicate: predicate,
      onDisallowed: onDisallowed,
    );
  }

  const FileUriPolicy._({
    required bool allowAll,
    required List<_ParsedUri> allowedPrefixes,
    required bool Function(FileUriContext context)? predicate,
    required DisallowedAction onDisallowed,
  }) : _allowAll = allowAll,
       _allowedPrefixes = allowedPrefixes,
       _predicate = predicate,
       _onDisallowed = onDisallowed;

  /// Admits every file URI except those that are never safe to fetch.
  ///
  /// Use only when every A2A caller and remote agent is trusted with the
  /// agent's credentials.
  factory FileUriPolicy.allowAll({
    DisallowedAction onDisallowed = DisallowedAction.placeholder,
  }) {
    if (onDisallowed == DisallowedAction.placeholder) {
      return _allowAllPolicy;
    }
    return FileUriPolicy._(
      allowAll: true,
      allowedPrefixes: const <_ParsedUri>[],
      predicate: null,
      onDisallowed: onDisallowed,
    );
  }

  /// Admits file URIs under any of [prefixes].
  factory FileUriPolicy.allowPrefixes(
    Iterable<String> prefixes, {
    DisallowedAction onDisallowed = DisallowedAction.placeholder,
  }) {
    return FileUriPolicy(allowedPrefixes: prefixes, onDisallowed: onDisallowed);
  }

  final bool _allowAll;
  final List<_ParsedUri> _allowedPrefixes;
  final bool Function(FileUriContext context)? _predicate;
  final DisallowedAction _onDisallowed;

  /// Action converters take when a file URI is not admitted.
  DisallowedAction get onDisallowed => _onDisallowed;

  /// Whether the file reference in [context] may reach the model.
  bool isAllowed(FileUriContext context) {
    if (_isProviderFileId(context.uri)) {
      return _allowAll || (_predicate != null && _predicate(context));
    }
    final _ParsedUri? parsed = _parseSafe(context.uri);
    if (parsed == null) {
      return false;
    }
    if (_allowAll) {
      return true;
    }
    for (final _ParsedUri prefix in _allowedPrefixes) {
      if (_isUnder(parsed, prefix)) {
        return true;
      }
    }
    return _predicate != null && _predicate(context);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! FileUriPolicy ||
        other._allowAll != _allowAll ||
        other._predicate != _predicate ||
        other._onDisallowed != _onDisallowed ||
        other._allowedPrefixes.length != _allowedPrefixes.length) {
      return false;
    }
    for (int i = 0; i < _allowedPrefixes.length; i += 1) {
      if (other._allowedPrefixes[i] != _allowedPrefixes[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    _allowAll,
    Object.hashAll(_allowedPrefixes),
    _predicate,
    _onDisallowed,
  );

  @override
  String toString() {
    if (_allowAll) {
      return 'FileUriPolicy.allowAll(onDisallowed: $_onDisallowed)';
    }
    final List<String> prefixes = _allowedPrefixes
        .map((_ParsedUri p) => '${p.scheme}://${p.authority}${p.rawPath}')
        .toList(growable: false);
    return 'FileUriPolicy(allowedPrefixes: $prefixes, '
        'predicate: $_predicate, onDisallowed: $_onDisallowed)';
  }
}

/// Default policy applied when none is set; it admits no file URIs.
final FileUriPolicy defaultFileUriPolicy = FileUriPolicy();

final FileUriPolicy _allowAllPolicy = FileUriPolicy._(
  allowAll: true,
  allowedPrefixes: const <_ParsedUri>[],
  predicate: null,
  onDisallowed: DisallowedAction.placeholder,
);
