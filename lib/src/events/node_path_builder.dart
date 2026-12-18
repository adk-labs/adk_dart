/// Path builder for hierarchical workflow node paths.
library;

/// Returns the parent of a node path string, as [NodePathBuilder] does.
///
/// Returns `''` for a top-level or empty path.
String parentNodePath(String path) {
  final int slash = path.lastIndexOf('/');
  return slash == -1 ? '' : path.substring(0, slash);
}

/// Appends a child segment to a node path, as [NodePathBuilder] does.
String joinNodePath(String? parentPath, String nodeName, [String? runId]) {
  final String segment = NodePathBuilder.segment(nodeName, runId);
  return (parentPath == null || parentPath.isEmpty)
      ? segment
      : '$parentPath/$segment';
}

/// Represents a path to a node in a hierarchical workflow.
///
/// A node path is a sequence of segments, each identifying a node instance,
/// typically in the form `node_name@run_id` or just `node_name`.
class NodePathBuilder {
  /// Formats a single path segment for [nodeName] and optional [runId].
  static String segment(String nodeName, [String? runId]) =>
      (runId == null || runId.isEmpty) ? nodeName : '$nodeName@$runId';

  /// Creates a node path from [segments].
  NodePathBuilder(Iterable<String> segments)
    : _segments = List<String>.unmodifiable(segments);

  final List<String> _segments;

  /// Parses a node path from a slash-separated string.
  factory NodePathBuilder.fromString(String path) {
    if (path.isEmpty) {
      return NodePathBuilder(const <String>[]);
    }
    return NodePathBuilder(path.split('/'));
  }

  /// Path segments.
  List<String> get segments => _segments;

  /// Name of the leaf node without its run ID suffix.
  String get nodeName {
    if (_segments.isEmpty) {
      return '';
    }
    return _segments.last.splitRunId().name;
  }

  /// Path with run IDs stripped from every segment (`wf@1/node@2` -> `wf/node`).
  String get staticPath {
    return _segments
        .map((String segment) => segment.splitRunId().name)
        .join('/');
  }

  /// Full leaf segment.
  String get leafSegment {
    if (_segments.isEmpty) {
      return '';
    }
    return _segments.last;
  }

  /// Run ID of the leaf segment, if present.
  String? get runId {
    if (_segments.isEmpty) {
      return null;
    }
    return _segments.last.splitRunId().runId;
  }

  /// Parent path, or `null` for root/empty paths.
  NodePathBuilder? get parent {
    if (_segments.length <= 1) {
      return null;
    }
    return NodePathBuilder(_segments.take(_segments.length - 1));
  }

  /// Returns a new path with [nodeName] appended.
  NodePathBuilder append(String nodeName, [String? runId]) {
    return NodePathBuilder(<String>[..._segments, segment(nodeName, runId)]);
  }

  /// Whether this path is a strict descendant of [ancestor].
  bool isDescendantOf(NodePathBuilder ancestor) {
    if (_segments.length <= ancestor._segments.length) {
      return false;
    }
    return _startsWith(ancestor._segments);
  }

  /// Whether this path is a direct child of [parent].
  bool isDirectChildOf(NodePathBuilder parent) {
    if (_segments.length != parent._segments.length + 1) {
      return false;
    }
    return _startsWith(parent._segments);
  }

  /// Whether [nodePath] is equal to or a descendant of this path.
  ///
  /// Root-level events (`nodePath == null || nodePath.isEmpty`) are always
  /// included.
  bool includesNodePath(String? nodePath) {
    if (nodePath == null || nodePath.isEmpty) {
      return true;
    }
    final NodePathBuilder path = NodePathBuilder.fromString(nodePath);
    return path == this || path.isDescendantOf(this);
  }

  /// Returns the direct child path from this path toward [descendant].
  NodePathBuilder getDirectChild(NodePathBuilder descendant) {
    if (descendant._segments.length <= _segments.length) {
      throw ArgumentError('Descendant path is not longer than self path');
    }
    if (!descendant._startsWith(_segments)) {
      throw ArgumentError('Descendant path does not start with self path');
    }
    return NodePathBuilder(descendant._segments.take(_segments.length + 1));
  }

  bool _startsWith(List<String> prefix) {
    if (_segments.length < prefix.length) {
      return false;
    }
    for (int i = 0; i < prefix.length; i++) {
      if (_segments[i] != prefix[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  String toString() => _segments.join('/');

  @override
  bool operator ==(Object other) {
    if (other is! NodePathBuilder ||
        other._segments.length != _segments.length) {
      return false;
    }
    for (int i = 0; i < _segments.length; i++) {
      if (_segments[i] != other._segments[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(_segments);
}

/// Hierarchical path representation for dynamic execution branches.
///
/// A branch path consists of dot-separated segments (e.g.
/// `segment1.segment2`), where each segment represents a node run and is
/// typically formatted as `node_name@run_id` or just `node_name`.
///
/// Example: `parent_agent@1.collect_user_info_tool@2.sub_workflow`.
///
/// This is the branch-scoping analog of [NodePathBuilder], which uses
/// slash-separated node paths. Branches are otherwise represented as plain
/// dot-separated strings throughout the workflow runtime; this helper
/// standardizes their construction.
class BranchPath {
  /// Creates a branch path from [segments].
  BranchPath(Iterable<String> segments)
    : _segments = List<String>.unmodifiable(segments);

  final List<String> _segments;

  /// Parses a branch path from a dot-separated string representation.
  factory BranchPath.fromString(String? path) {
    if (path == null || path.isEmpty) {
      return BranchPath(const <String>[]);
    }
    return BranchPath(path.split('.'));
  }

  /// A copy of the path segments.
  List<String> get segments => List<String>.from(_segments);

  /// Returns the run IDs embedded across path segments (e.g. `segment@run_id`).
  List<String> get orderedRunIds {
    final List<String> runIds = <String>[];
    for (final String segment in _segments) {
      final int marker = segment.lastIndexOf('@');
      if (marker >= 0 && marker < segment.length - 1) {
        runIds.add(segment.substring(marker + 1));
      }
    }
    return List<String>.unmodifiable(runIds);
  }

  /// Extracts all run IDs from all segments in this path.
  Set<String> get runIds => Set<String>.from(orderedRunIds);

  /// Parent branch path, or `null` for root/empty branch paths.
  BranchPath? get parent {
    if (_segments.length <= 1) {
      return null;
    }
    return BranchPath(_segments.take(_segments.length - 1));
  }

  /// Whether this path is a strict descendant of [ancestor].
  bool isDescendantOf(BranchPath ancestor) {
    if (_segments.length <= ancestor._segments.length) {
      return false;
    }
    for (int i = 0; i < ancestor._segments.length; i += 1) {
      if (_segments[i] != ancestor._segments[i]) {
        return false;
      }
    }
    return true;
  }

  /// Finds the common prefix of [paths].
  static BranchPath commonPrefix(Iterable<BranchPath> paths) {
    final List<BranchPath> pathList = paths.toList(growable: false);
    if (pathList.isEmpty) {
      return BranchPath(const <String>[]);
    }
    int minLen = pathList.first._segments.length;
    for (final BranchPath p in pathList) {
      if (p._segments.length < minLen) {
        minLen = p._segments.length;
      }
    }
    final List<String> common = <String>[];
    for (int i = 0; i < minLen; i += 1) {
      final String seg = pathList.first._segments[i];
      if (pathList.every((BranchPath p) => p._segments[i] == seg)) {
        common.add(seg);
      } else {
        break;
      }
    }
    return BranchPath(common);
  }

  /// Whether [branch] is the sub-branch a tool message is published on.
  static bool isToolBranch(
    String branch,
    String nodeName,
    Set<String> toolCallIds,
  ) {
    final List<String> segments = BranchPath.fromString(branch).segments;
    if (segments.isEmpty) {
      return false;
    }
    final String last = segments.last;
    final int at = last.lastIndexOf('@');
    if (at == -1) {
      return false;
    }
    final String leafName = last.substring(0, at);
    final String trailingId = last.substring(at + 1);
    if (!toolCallIds.contains(trailingId)) {
      return false;
    }
    return leafName != nodeName;
  }

  /// Returns a new [BranchPath] with a single [segment] appended.
  ///
  /// When [runId] is provided the segment is formatted as `segment@runId`.
  /// [runId] must not be combined with a dot-separated [segment].
  BranchPath append(String segment, {String? runId}) {
    if (runId != null) {
      if (segment.contains('.')) {
        throw ArgumentError(
          'runId cannot be provided when segment is a dot-separated path.',
        );
      }
      return BranchPath(<String>[..._segments, '$segment@$runId']);
    }
    final Iterable<String> newSegments = segment
        .split('.')
        .where((String s) => s.isNotEmpty);
    return BranchPath(<String>[..._segments, ...newSegments]);
  }

  /// Returns a new [BranchPath] with the segments of [other] appended.
  BranchPath appendPath(BranchPath other) {
    return BranchPath(<String>[..._segments, ...other._segments]);
  }

  /// Creates a new dot-separated branch path string by appending a segment.
  ///
  /// Examples:
  /// ```dart
  /// BranchPath.createSubBranch('parent', name: 'child', runId: '1');
  /// // -> 'parent.child@1'
  /// BranchPath.createSubBranch(null, name: 'agent'); // -> 'agent'
  /// ```
  static String createSubBranch(
    String? baseBranch, {
    required String name,
    String? runId,
  }) {
    return BranchPath.fromString(
      baseBranch,
    ).append(name, runId: runId).toString();
  }

  /// Whether [path] is [ancestor] or lies below it.
  static bool isSameOrBelow(String path, String ancestor) {
    return path == ancestor ||
        (path.length > ancestor.length &&
            path.startsWith(ancestor) &&
            path.codeUnitAt(ancestor.length) == 0x2E);
  }

  /// Whether any segment of [path] strictly below [base] is a tool branch.
  static bool hasToolSegmentBelow(
    String? path,
    String? base,
    String nodeName,
    Set<String> toolCallIds,
  ) {
    if (path == null || path.isEmpty || toolCallIds.isEmpty) {
      return false;
    }
    final String subPath;
    if (base != null && base.isNotEmpty) {
      if (!(path.length > base.length &&
          path.startsWith(base) &&
          path.codeUnitAt(base.length) == 0x2E)) {
        return false;
      }
      subPath = path.substring(base.length + 1);
    } else {
      subPath = path;
    }
    for (final String segment in subPath.split('.')) {
      final int at = segment.lastIndexOf('@');
      if (at != -1) {
        final String leafName = segment.substring(0, at);
        final String trailingId = segment.substring(at + 1);
        if (toolCallIds.contains(trailingId) && leafName != nodeName) {
          return true;
        }
      }
    }
    return false;
  }

  @override
  String toString() => _segments.join('.');

  @override
  bool operator ==(Object other) {
    if (other is! BranchPath || other._segments.length != _segments.length) {
      return false;
    }
    for (int i = 0; i < _segments.length; i++) {
      if (_segments[i] != other._segments[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(_segments);
}

/// Represents an atomic segment in a hierarchical node path.
class _NodePathSegment {
  const _NodePathSegment({required this.name, this.runId});

  /// The node or agent identifier.
  final String name;

  /// The optional execution run identifier.
  final String? runId;
}

/// Extension on [String] for splitting node paths with optional run IDs.
extension on String {
  /// Splits a node path token into its base name and optional run identifier.
  _NodePathSegment splitRunId() {
    final int marker = lastIndexOf('@');
    if (marker < 0) {
      return _NodePathSegment(name: this);
    }
    return _NodePathSegment(
      name: substring(0, marker),
      runId: substring(marker + 1),
    );
  }
}

