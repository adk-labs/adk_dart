/// Base abstractions for local or remote execution environments.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../agents/context.dart';
import 'environment_scope.dart';

export 'environment_scope.dart' show EnvironmentScope;

/// Returns `true` when [value] contains any unpaired UTF-16 surrogate code unit.
bool hasLoneUtf16Surrogates(String value) {
  for (int i = 0; i < value.length; i++) {
    final int unit = value.codeUnitAt(i);
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 >= value.length) {
        return true;
      }
      final int next = value.codeUnitAt(i + 1);
      if (next < 0xDC00 || next > 0xDFFF) {
        return true;
      }
      i += 1;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return true;
    }
  }
  return false;
}

/// Normalizes [content] (`String` or `List<int>`) into raw bytes for [BaseEnvironment.writeFile].
///
/// Throws a [FormatException] when a [String] contains lone UTF-16 surrogates,
/// or an [ArgumentError] when [content] is neither a [String] nor a `List<int>`.
Uint8List encodeWriteFileContent(Object content) {
  if (content is Uint8List) {
    return content;
  }
  if (content is List<int>) {
    return Uint8List.fromList(content);
  }
  if (content is String) {
    if (hasLoneUtf16Surrogates(content)) {
      throw const FormatException(
        'Cannot UTF-8 encode string containing lone UTF-16 surrogates.',
      );
    }
    return Uint8List.fromList(utf8.encode(content));
  }
  throw ArgumentError.value(
    content,
    'content',
    'content must be String or List<int>, got ${content.runtimeType}',
  );
}

/// Result of one command execution inside an environment.
class EnvironmentExecutionResult {
  /// Creates an execution result.
  const EnvironmentExecutionResult({
    required this.exitCode,
    this.stdout = '',
    this.stderr = '',
    this.timedOut = false,
  });

  /// Process exit code.
  final int exitCode;

  /// Captured standard output.
  final String stdout;

  /// Captured standard error.
  final String stderr;

  /// Whether the process exceeded its timeout and was terminated.
  final bool timedOut;
}

/// Contract for environments that expose shell execution and file I/O.
abstract class BaseEnvironment {
  /// Creates an environment optionally rooted at [workingDirectory] (or [workingDir]).
  BaseEnvironment({Directory? workingDirectory, Directory? workingDir})
    : _configuredWorkingDirectory = (workingDir ?? workingDirectory)?.absolute;

  final Directory? _configuredWorkingDirectory;

  /// The absolute path to the environment's working directory.
  ///
  /// `null` when the environment does not know its working directory yet,
  /// for example a temporary directory that [initialize] creates. An
  /// environment whose working directory is a fixed path returns it before
  /// [initialize]. The default implementation returns `null` unless an
  /// explicit directory was passed to [BaseEnvironment.new].
  Directory? get workingDir => _configuredWorkingDirectory;

  /// Workspace root used by environment operations when known, falling back to
  /// `Directory.current.absolute` for backward compatibility.
  Directory get workingDirectory => workingDir ?? Directory.current.absolute;

  /// Whether this environment has been initialized and not yet closed.
  bool isInitialized = false;

  /// Which agent runs share one resource of this environment.
  ///
  /// The environment and skill toolsets run [initialize] one call at a time
  /// within a scope: for the whole environment with [EnvironmentScope.shared],
  /// per user with [EnvironmentScope.user], and per session with
  /// [EnvironmentScope.session].
  ///
  /// The value must not change during the life of the environment. The
  /// default implementation returns [EnvironmentScope.shared].
  EnvironmentScope get scope => EnvironmentScope.shared;

  /// Performs any setup required before tool calls, optionally using [ctx].
  ///
  /// The resource ID stored in state can outlive its resource: a backend may
  /// delete an idle resource, and [release] called outside an agent run does
  /// not save its state changes. When the resource that an ID names no longer
  /// exists, [initialize] should create a new one and replace the ID in state
  /// instead of failing.
  Future<void> initialize({Context? ctx}) async {}

  /// Releases any resources retained by the environment.
  ///
  /// With a [EnvironmentScope.user] or [EnvironmentScope.session] scope,
  /// [close] must not destroy a resource that a later run can reconnect to
  /// through state, since other instances of the agent may still be using it.
  /// [release] destroys one.
  Future<void> close() async {}

  /// Destroys the resource that the environment keeps for [ctx].
  ///
  /// Which resource that is depends on [scope]. With
  /// [EnvironmentScope.session], it is the resource of the session of [ctx].
  /// With [EnvironmentScope.user], it is the resource that all sessions of the
  /// user of [ctx] share, so the user's other sessions lose it too. With
  /// [EnvironmentScope.shared] this does nothing; [close] releases that
  /// resource. The default implementation is a no-op, so an application can
  /// call it on any environment.
  ///
  /// Calling it again, or when the resource no longer exists, does nothing.
  /// An implementation also clears what it keeps in `ctx.state`, so the next
  /// tool call creates a new resource.
  ///
  /// Code outside an agent run, such as code that deletes a session, passes a
  /// context that it makes from the session. State changes on such a context
  /// are not saved.
  Future<void> release(Context ctx) async {}

  /// Executes [command] within [workingDirectory], optionally using [ctx].
  Future<EnvironmentExecutionResult> execute(
    String command, {
    Duration? timeout,
    Context? ctx,
  });

  /// Reads bytes from a file relative to [workingDirectory], optionally using [ctx].
  ///
  /// Throws an [ArgumentError] if the environment rejects the path, such as a
  /// relative path or an absolute path under the working directory that escapes
  /// it.
  Future<List<int>> readFile(Object path, {Context? ctx});

  /// Streams raw byte chunks from a file relative to [workingDirectory].
  ///
  /// The default implementation reads the full file via [readFile] with [ctx]
  /// and yields it as a single chunk when non-empty. Subclasses may override
  /// this to stream in fixed-size chunks without buffering the entire file in
  /// memory.
  ///
  /// Throws an [ArgumentError] if the environment rejects the path, such as a
  /// relative path or an absolute path under the working directory that escapes
  /// it.
  Stream<List<int>> readFileStream(Object path, {Context? ctx}) async* {
    final List<int> data = await readFile(path, ctx: ctx);
    if (data.isNotEmpty) {
      yield data;
    }
  }

  /// Writes [content] (`String` or `List<int>`) to a file relative to [workingDirectory].
  ///
  /// Throws an [ArgumentError] if the environment rejects the path, such as a
  /// relative path or an absolute path under the working directory that escapes
  /// it.
  Future<void> writeFile(Object path, covariant Object content, {Context? ctx});
}

String _posixNormPath(String input) {
  final bool isAbsolute = input.startsWith('/');
  final List<String> stack = <String>[];
  for (final String segment in input.split('/')) {
    if (segment.isEmpty || segment == '.') {
      continue;
    }
    if (segment == '..') {
      if (stack.isNotEmpty && stack.last != '..') {
        stack.removeLast();
      } else if (!isAbsolute) {
        stack.add('..');
      }
    } else {
      stack.add(segment);
    }
  }
  if (isAbsolute) {
    return '/${stack.join('/')}';
  }
  return stack.isEmpty ? '.' : stack.join('/');
}

/// Resolves a file [path] against a remote sandbox [workspaceRoot].
///
/// Relative paths are anchored at [workspaceRoot] and normalized lexically;
/// a relative path whose normalization escapes the root throws [ArgumentError],
/// so model-supplied `..` segments cannot reach files outside the workspace.
/// An absolute path passes through unchanged (with leading slashes
/// canonicalized) unless it starts with [workspaceRoot]: such a path claims to
/// be inside the workspace, so it is validated the same way and a `..`
/// traversal spelled in absolute form is refused too.
String resolveSandboxPath(Object path, {required String workspaceRoot}) {
  // Windows path objects preserve backslash separators, so normalize path
  // objects while leaving raw String inputs untouched.
  final String raw = switch (path) {
    FileSystemEntity entity => entity.path.replaceAll(r'\', '/'),
    Uri uri => uri.toFilePath().replaceAll(r'\', '/'),
    _ => '$path',
  };
  final String normalizedRoot = _posixNormPath(workspaceRoot);
  final String anchored;
  if (raw.startsWith('/')) {
    // Collapse multiple leading slashes (e.g. '//workspace/..') before
    // checking whether the path lies under workspaceRoot.
    final String absolute = '/${raw.replaceFirst(RegExp(r'^/+'), '')}';
    if (absolute != normalizedRoot &&
        !absolute.startsWith('$normalizedRoot/')) {
      return absolute;
    }
    anchored = _posixNormPath(absolute);
  } else {
    anchored = _posixNormPath('$normalizedRoot/$raw');
  }
  final bool withinRoot =
      anchored == normalizedRoot ||
      (normalizedRoot == '/'
          ? anchored.startsWith('/')
          : anchored.startsWith('$normalizedRoot/'));
  if (!withinRoot) {
    throw ArgumentError('Path escapes working directory: $raw');
  }
  return anchored;
}
