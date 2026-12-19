/// Core abstractions for runtime-executable tools.
library;

import 'dart:typed_data';

import '../models/llm_request.dart';
import '../types/content.dart';
import 'tool_configs.dart';
import 'tool_context.dart';

/// Controls whether the model waits for a tool's response in Live API mode.
enum ToolBehavior {
  /// The model waits for the tool response before continuing, unless the user interrupts.
  blocking('BLOCKING'),

  /// The model continues the conversation while the tool runs.
  nonBlocking('NON_BLOCKING');

  /// Creates a [ToolBehavior] with its [wireValue].
  const ToolBehavior(this.wireValue);

  /// Wire format string representation.
  final String wireValue;
}

/// Live function-declaration behavior compatibility extension on [FunctionDeclaration].
extension LiveFunctionDeclarationBehavior on FunctionDeclaration {}

/// Base contract for one callable tool exposed to the model runtime.
abstract class BaseTool {
  /// Creates a tool with a stable [name] and user-visible [description].
  BaseTool({
    required this.name,
    required this.description,
    this.title,
    this.isLongRunning = false,
    this.defersResponse = false,
    this.customMetadata,
    this.behavior,
    this.responseScheduling,
  });

  /// Unique tool name used in function-calling payloads.
  String name;

  /// Human-readable purpose text shown to the model.
  String description;

  /// Optional human-readable display title for the tool.
  String? title;

  /// Human-readable display title for this tool, if available.
  String? get displayTitle => title;

  /// Whether the tool can outlive a single response turn.
  bool isLongRunning;

  /// Whether response event creation is handled by framework code elsewhere.
  bool defersResponse;

  /// Arbitrary metadata attached to this tool declaration.
  Map<String, dynamic>? customMetadata;

  /// Controls whether the model waits for the tool's response (Live API only).
  ///
  /// Sent on the tool's function declaration. In live mode, ADK runs every
  /// function call in a background task regardless of this setting.
  ///
  /// - [ToolBehavior.nonBlocking]: the model continues the conversation while
  ///   the tool runs.
  /// - [ToolBehavior.blocking]: the model waits for the tool response before
  ///   continuing, unless the user interrupts.
  /// - `null`: declared [ToolBehavior.nonBlocking] if [responseScheduling] is
  ///   set; otherwise left unset, so the model backend's default applies.
  ToolBehavior? behavior;

  /// Live response scheduling policy for this tool.
  FunctionResponseScheduling? responseScheduling;

  /// Whether grounding metadata from this tool should propagate to the parent response.
  bool get propagateGroundingMetadata => false;

  /// Returns the function declaration exposed to the model, if any.
  FunctionDeclaration? getDeclaration() => null;

  /// Whether this tool call requires human confirmation before execution.
  ///
  /// When returning `true`, the framework confirmation gate holds the call back.
  Future<bool> checkRequireConfirmation(
    Map<String, dynamic> args,
    ToolContext toolContext,
  ) async => false;

  /// Returns the confirmation hint shown when [checkRequireConfirmation]
  /// triggers for [args] and [toolContext].
  String getConfirmationHint(
    Map<String, dynamic> args,
    ToolContext toolContext,
  ) =>
      'Please approve or reject the tool call $name() by responding with a '
      'FunctionResponse with an expected ToolConfirmation payload.';

  /// Executes the tool and returns a JSON-like response payload.
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  });

  /// Returns a telemetry error type when [response] represents a tool error.
  ///
  /// Tool implementations can return structured error payloads instead of
  /// throwing. This hook lets telemetry record those failures consistently.
  String? detectErrorInResponse(Object? response) => null;

  /// Mutates outgoing [llmRequest] before model generation.
  ///
  /// The default behavior appends this tool to the request tool list.
  Future<void> processLlmRequest({
    required ToolContext toolContext,
    required LlmRequest llmRequest,
  }) async {
    llmRequest.appendTools(<BaseTool>[this]);
  }

  /// Unwraps a 2-branch optional union type annotation (`T | None`,
  /// `Optional[T]`, `Union[T, None]`, or `T?`) to its underlying type `T`.
  ///
  /// Returns `null` when [typeAnnotation] is a multi-type non-optional union
  /// (`X | Y`), a 3+ branch union (`X | Y | None`), or an untyped `Any` /
  /// `Object` / `dynamic` annotation that cannot be safely coerced from config.
  static String? unwrapOptionalParameterType(String typeAnnotation) {
    String trimmed = typeAnnotation.trim();
    if (trimmed.isEmpty) {
      return null;
    }

    // Handle PEP 604 `A | B` union syntax at top level.
    final List<String> pipeBranches = _splitTopLevel(trimmed, '|');
    if (pipeBranches.length > 1) {
      if (pipeBranches.length != 2) {
        return null;
      }
      final List<String> nonNull = pipeBranches
          .map((String s) => s.trim())
          .where((String s) => !_isNullTypeName(s))
          .toList(growable: false);
      if (nonNull.length != 1) {
        return null;
      }
      trimmed = nonNull.first;
    } else if (_startsWithGeneric(trimmed, 'Optional')) {
      final String inner = _extractGenericInner(trimmed, 'Optional');
      final List<String> args = _splitTopLevel(inner, ',');
      if (args.length != 1) {
        return null;
      }
      trimmed = args.first.trim();
    } else if (_startsWithGeneric(trimmed, 'Union')) {
      final String inner = _extractGenericInner(trimmed, 'Union');
      final List<String> args = _splitTopLevel(inner, ',');
      if (args.length != 2) {
        return null;
      }
      final List<String> nonNull = args
          .map((String s) => s.trim())
          .where((String s) => !_isNullTypeName(s))
          .toList(growable: false);
      if (nonNull.length != 1) {
        return null;
      }
      trimmed = nonNull.first;
    } else if (trimmed.endsWith('?')) {
      trimmed = trimmed.substring(0, trimmed.length - 1).trim();
    }

    // Check if the unwrapped type itself is still a union.
    if (_splitTopLevel(trimmed, '|').length > 1 ||
        _startsWithGeneric(trimmed, 'Union')) {
      return null;
    }
    if (_isUntypedAnnotation(trimmed)) {
      return null;
    }
    return trimmed;
  }

  /// Resolves and validates tool constructor keyword arguments from [config]
  /// according to [parameterTypes] (mapping parameter name to type annotation).
  ///
  /// Optional 2-branch unions (`T | None`, `Optional[T]`, `T?`) are unwrapped
  /// to `T`, while multi-type unions (`int | str`, `int | str | None`) and
  /// untyped (`Any`, `list[Any]`) parameters are skipped.
  static Map<String, Object?> resolveConfigKwargs(
    ToolArgsConfig config,
    Map<String, String> parameterTypes, {
    String configAbsPath = '',
    String toolClassName = 'BaseTool',
    bool acceptVarKwargs = false,
    String? varKwargsType,
    Map<String, Object? Function(Map<String, Object?>)>? modelFactories,
    Object? Function(String fullyQualifiedName)? symbolResolver,
    bool? isWindows,
  }) {
    final Map<String, Object?> kwargs = <String, Object?>{};
    final Map<String, Object?> configDict = config.toJson();

    final List<String> unknownArgs = <String>[
      for (final String key in configDict.keys)
        if (key == 'self' ||
            (!parameterTypes.containsKey(key) && !acceptVarKwargs))
          key,
    ]..sort();
    if (unknownArgs.isNotEmpty) {
      throw ArgumentError(
        'Unknown arguments for $toolClassName: ${unknownArgs.join(', ')}.',
      );
    }

    final bool resolvedIsWindows = isWindows ?? _inferIsWindows();

    for (final MapEntry<String, String> entry in parameterTypes.entries) {
      final String paramName = entry.key;
      if (!configDict.containsKey(paramName)) {
        continue;
      }
      kwargs[paramName] = _validateAndAdaptConfigValue(
        name: paramName,
        value: configDict[paramName],
        rawAnnotation: entry.value,
        configAbsPath: configAbsPath,
        toolClassName: toolClassName,
        isWindows: resolvedIsWindows,
        modelFactories: modelFactories,
        symbolResolver: symbolResolver,
      );
    }

    if (acceptVarKwargs) {
      for (final MapEntry<String, Object?> entry in configDict.entries) {
        if (parameterTypes.containsKey(entry.key) || entry.key == 'self') {
          continue;
        }
        if (varKwargsType != null && varKwargsType.isNotEmpty) {
          kwargs[entry.key] = _validateAndAdaptConfigValue(
            name: entry.key,
            value: entry.value,
            rawAnnotation: varKwargsType,
            configAbsPath: configAbsPath,
            toolClassName: toolClassName,
            isWindows: resolvedIsWindows,
            modelFactories: modelFactories,
            symbolResolver: symbolResolver,
          );
        } else {
          throw ArgumentError('Unsupported parsing for argument: ${entry.key}.');
        }
      }
    }
    return kwargs;
  }

  /// Instantiates a tool of type [T] from [config] using [parameterTypes] and
  /// [builder].
  static T fromConfig<T extends BaseTool>(
    ToolArgsConfig config, {
    String configAbsPath = '',
    required Map<String, String> parameterTypes,
    required T Function(Map<String, Object?> kwargs) builder,
    String? toolClassName,
    bool acceptVarKwargs = false,
    String? varKwargsType,
    Map<String, Object? Function(Map<String, Object?>)>? modelFactories,
    Object? Function(String fullyQualifiedName)? symbolResolver,
    bool? isWindows,
  }) {
    final Map<String, Object?> kwargs = resolveConfigKwargs(
      config,
      parameterTypes,
      configAbsPath: configAbsPath,
      toolClassName: toolClassName ?? '$T',
      acceptVarKwargs: acceptVarKwargs,
      varKwargsType: varKwargsType,
      modelFactories: modelFactories,
      symbolResolver: symbolResolver,
      isWindows: isWindows,
    );
    return builder(kwargs);
  }
}

bool _inferIsWindows() {
  try {
    final String path = Uri.base.toFilePath();
    return path.length >= 3 && path[1] == ':' && path[2] == '\\';
  } catch (_) {
    return false;
  }
}

Object? _validateAndAdaptConfigValue({
  required String name,
  required Object? value,
  required String rawAnnotation,
  required String configAbsPath,
  required String toolClassName,
  required bool isWindows,
  Map<String, Object? Function(Map<String, Object?>)>? modelFactories,
  Object? Function(String fullyQualifiedName)? symbolResolver,
}) {
  final String annotation = _stripAnnotated(rawAnnotation.trim());
  if (annotation.isEmpty) {
    throw ArgumentError('Unsupported parsing for argument: $name.');
  }

  final List<String> unionBranches = _splitUnionBranches(annotation);
  if (unionBranches.length > 1) {
    final bool allowsNull = unionBranches.any(_isNullTypeName);
    if (value == null) {
      if (allowsNull) {
        return null;
      }
      throw ArgumentError(
        "Invalid value for $toolClassName argument '$name': "
        'value cannot be null.',
      );
    }
    final List<String> nonNullBranches = unionBranches
        .where((String b) => !_isNullTypeName(b))
        .map((String b) => _stripAnnotated(b.trim()))
        .toList(growable: false);
    if (nonNullBranches.isEmpty) {
      throw ArgumentError('Unsupported parsing for argument: $name.');
    }
    // Validate all non-null branches for unsupported types first.
    for (final String branch in nonNullBranches) {
      _assertSupportedAnnotation(
        branch,
        name: name,
        isWindows: isWindows,
        modelFactories: modelFactories,
      );
    }
    final bool unionHasStr = nonNullBranches.any(
      (String b) => _isStrTypeName(b),
    );
    Object? lastError;
    for (final String branch in nonNullBranches) {
      try {
        return _validateAndAdaptSingleBranch(
          name: name,
          value: value,
          annotation: branch,
          configAbsPath: configAbsPath,
          toolClassName: toolClassName,
          isWindows: isWindows,
          resolveCallableStrings: !unionHasStr,
          modelFactories: modelFactories,
          symbolResolver: symbolResolver,
        );
      } on ArgumentError catch (error) {
        lastError = error;
      }
    }
    throw ArgumentError(
      "Invalid value for $toolClassName argument '$name': $lastError",
    );
  }

  if (_isNullTypeName(annotation)) {
    if (value == null) {
      return null;
    }
    throw ArgumentError(
      "Invalid value for $toolClassName argument '$name': expected null.",
    );
  }

  _assertSupportedAnnotation(
    annotation,
    name: name,
    isWindows: isWindows,
    modelFactories: modelFactories,
  );

  if (value == null) {
    if (_isUntypedAnnotation(annotation)) {
      return null;
    }
    throw ArgumentError(
      "Invalid value for $toolClassName argument '$name': "
      'value cannot be null.',
    );
  }

  return _validateAndAdaptSingleBranch(
    name: name,
    value: value,
    annotation: annotation,
    configAbsPath: configAbsPath,
    toolClassName: toolClassName,
    isWindows: isWindows,
    resolveCallableStrings: true,
    modelFactories: modelFactories,
    symbolResolver: symbolResolver,
  );
}

void _assertSupportedAnnotation(
  String rawAnnotation, {
  required String name,
  required bool isWindows,
  Map<String, Object? Function(Map<String, Object?>)>? modelFactories,
}) {
  final String annotation = _stripAnnotated(rawAnnotation.trim());
  if (annotation.isEmpty) {
    throw ArgumentError('Unsupported parsing for argument: $name.');
  }
  final String lower = annotation.toLowerCase();
  if (_isForeignPathTypeName(lower, isWindows: isWindows) ||
      lower == 'protocol') {
    throw ArgumentError('Unsupported parsing for argument: $name.');
  }
  if (_isUntypedAnnotation(annotation) ||
      _isPrimitiveTypeName(annotation) ||
      _isPathTypeName(annotation) ||
      _isCallableTypeName(annotation)) {
    return;
  }
  if (_isListType(annotation)) {
    final String inner = _extractListInnerType(annotation);
    if (inner.isNotEmpty) {
      for (final String part in _splitTopLevel(inner, ',')) {
        if (part.trim() != '...') {
          _assertSupportedAnnotation(
            part.trim(),
            name: name,
            isWindows: isWindows,
            modelFactories: modelFactories,
          );
        }
      }
    }
    return;
  }
  if (_isSetType(annotation)) {
    final String inner = _extractSetInnerType(annotation);
    if (inner.isNotEmpty) {
      _assertSupportedAnnotation(
        inner,
        name: name,
        isWindows: isWindows,
        modelFactories: modelFactories,
      );
    }
    return;
  }
  if (_isDictType(annotation)) {
    final (String? kType, String? vType) = _extractDictInnerTypes(annotation);
    if (kType != null) {
      _assertSupportedAnnotation(
        kType,
        name: name,
        isWindows: isWindows,
        modelFactories: modelFactories,
      );
    }
    if (vType != null) {
      _assertSupportedAnnotation(
        vType,
        name: name,
        isWindows: isWindows,
        modelFactories: modelFactories,
      );
    }
    return;
  }
  if (modelFactories != null && modelFactories.containsKey(annotation)) {
    return;
  }
  throw ArgumentError('Unsupported parsing for argument: $name.');
}

Object? _validateAndAdaptSingleBranch({
  required String name,
  required Object value,
  required String annotation,
  required String configAbsPath,
  required String toolClassName,
  required bool isWindows,
  required bool resolveCallableStrings,
  Map<String, Object? Function(Map<String, Object?>)>? modelFactories,
  Object? Function(String fullyQualifiedName)? symbolResolver,
}) {
  if (_isUntypedAnnotation(annotation)) {
    return value;
  }

  final String lower = annotation.trim().toLowerCase();
  if (lower == 'int') {
    if (value is int && value is! bool) {
      return value;
    }
    throw ArgumentError(
      "Invalid value for $toolClassName argument '$name': expected int, "
      'got ${value.runtimeType}.',
    );
  }
  if (lower == 'float' || lower == 'double' || lower == 'num') {
    if (value is num && value is! bool) {
      return lower == 'num' ? value : value.toDouble();
    }
    throw ArgumentError(
      "Invalid value for $toolClassName argument '$name': expected $lower, "
      'got ${value.runtimeType}.',
    );
  }
  if (lower == 'bool') {
    if (value is bool) {
      return value;
    }
    throw ArgumentError(
      "Invalid value for $toolClassName argument '$name': expected bool, "
      'got ${value.runtimeType}.',
    );
  }
  if (_isStrTypeName(annotation)) {
    if (value is String) {
      return value;
    }
    throw ArgumentError(
      "Invalid value for $toolClassName argument '$name': expected String, "
      'got ${value.runtimeType}.',
    );
  }

  if (_isPathTypeName(annotation)) {
    if (value is! String || value is TypedData) {
      throw ArgumentError(
        "Invalid value for $toolClassName argument '$name': expected path "
        'string, got ${value.runtimeType}.',
      );
    }
    return _resolveConfigPath(
      value,
      annotation: annotation,
      configAbsPath: configAbsPath,
      isWindows: isWindows,
    );
  }

  if (_isCallableTypeName(annotation)) {
    if (value is Function) {
      return value;
    }
    if (value is String && resolveCallableStrings) {
      if (symbolResolver == null) {
        throw ArgumentError(
          "Invalid value for $toolClassName argument '$name': cannot resolve "
          "callable '$value' without symbolResolver.",
        );
      }
      try {
        final Object? resolved = symbolResolver(value);
        if (resolved is! Function) {
          throw ArgumentError("Resolved symbol '$value' is not callable.");
        }
        return resolved;
      } catch (error) {
        throw ArgumentError(
          "Invalid value for $toolClassName argument '$name': $error",
        );
      }
    }
    throw ArgumentError(
      "Invalid value for $toolClassName argument '$name': expected callable, "
      'got ${value.runtimeType}.',
    );
  }

  if (_isListType(annotation)) {
    if (value is! List || value is TypedData) {
      throw ArgumentError(
        "Invalid value for $toolClassName argument '$name': expected list, "
        'got ${value.runtimeType}.',
      );
    }
    final String inner = _extractListInnerType(annotation);
    if (inner.isEmpty) {
      return List<Object?>.from(value);
    }
    final List<String> tupleTypes = _splitTopLevel(inner, ',');
    final bool isTuple =
        _startsWithGeneric(annotation.trim(), 'tuple') ||
        _startsWithGeneric(annotation.trim(), 'Tuple');
    if (isTuple && !(tupleTypes.length == 2 && tupleTypes[1].trim() == '...')) {
      if (value.length != tupleTypes.length) {
        throw ArgumentError(
          "Invalid value for $toolClassName argument '$name': expected tuple "
          'of length ${tupleTypes.length}, got ${value.length}.',
        );
      }
      return <Object?>[
        for (int i = 0; i < value.length; i += 1)
          _validateAndAdaptConfigValue(
            name: name,
            value: value[i],
            rawAnnotation: tupleTypes[i].trim(),
            configAbsPath: configAbsPath,
            toolClassName: toolClassName,
            isWindows: isWindows,
            modelFactories: modelFactories,
            symbolResolver: symbolResolver,
          ),
      ];
    }
    final String elemType = tupleTypes.first.trim();
    return <Object?>[
      for (final Object? item in value)
        _validateAndAdaptConfigValue(
          name: name,
          value: item,
          rawAnnotation: elemType,
          configAbsPath: configAbsPath,
          toolClassName: toolClassName,
          isWindows: isWindows,
          modelFactories: modelFactories,
          symbolResolver: symbolResolver,
        ),
    ];
  }

  if (_isSetType(annotation)) {
    if (value is! Iterable || value is TypedData) {
      throw ArgumentError(
        "Invalid value for $toolClassName argument '$name': expected set/list, "
        'got ${value.runtimeType}.',
      );
    }
    final String inner = _extractSetInnerType(annotation);
    if (inner.isEmpty) {
      return Set<Object?>.from(value);
    }
    return <Object?>{
      for (final Object? item in value)
        _validateAndAdaptConfigValue(
          name: name,
          value: item,
          rawAnnotation: inner,
          configAbsPath: configAbsPath,
          toolClassName: toolClassName,
          isWindows: isWindows,
          modelFactories: modelFactories,
          symbolResolver: symbolResolver,
        ),
    };
  }

  if (_isDictType(annotation)) {
    if (value is! Map) {
      throw ArgumentError(
        "Invalid value for $toolClassName argument '$name': expected map, "
        'got ${value.runtimeType}.',
      );
    }
    final (String? keyType, String? valType) = _extractDictInnerTypes(
      annotation,
    );
    final Map<Object?, Object?> result = <Object?, Object?>{};
    for (final MapEntry<Object?, Object?> entry in value.entries) {
      final Object? adaptedKey = keyType == null
          ? entry.key
          : _validateAndAdaptConfigValue(
              name: name,
              value: entry.key,
              rawAnnotation: keyType,
              configAbsPath: configAbsPath,
              toolClassName: toolClassName,
              isWindows: isWindows,
              modelFactories: modelFactories,
              symbolResolver: symbolResolver,
            );
      final Object? adaptedVal = valType == null
          ? entry.value
          : _validateAndAdaptConfigValue(
              name: name,
              value: entry.value,
              rawAnnotation: valType,
              configAbsPath: configAbsPath,
              toolClassName: toolClassName,
              isWindows: isWindows,
              modelFactories: modelFactories,
              symbolResolver: symbolResolver,
            );
      result[adaptedKey] = adaptedVal;
    }
    return result;
  }

  final Object? Function(Map<String, Object?>)? factory =
      modelFactories?[annotation];
  if (factory != null) {
    if (value is! Map) {
      throw ArgumentError(
        "Invalid value for $toolClassName argument '$name': expected object "
        'map for $annotation, got ${value.runtimeType}.',
      );
    }
    try {
      return factory(value.map((Object? k, Object? v) => MapEntry('$k', v)));
    } catch (error) {
      throw ArgumentError(
        "Invalid value for $toolClassName argument '$name': $error",
      );
    }
  }

  throw ArgumentError('Unsupported parsing for argument: $name.');
}

String _stripAnnotated(String typeName) {
  String trimmed = typeName.trim();
  while (_startsWithGeneric(trimmed, 'Annotated')) {
    final String inner = _extractGenericInner(trimmed, 'Annotated');
    final List<String> parts = _splitTopLevel(inner, ',');
    if (parts.isEmpty) {
      break;
    }
    trimmed = parts.first.trim();
  }
  return trimmed;
}

List<String> _splitUnionBranches(String annotation) {
  String trimmed = annotation.trim();
  if (trimmed.endsWith('?')) {
    final String base = trimmed.substring(0, trimmed.length - 1).trim();
    return <String>[..._splitUnionBranches(base), 'None'];
  }
  if (_startsWithGeneric(trimmed, 'Optional')) {
    final String inner = _extractGenericInner(trimmed, 'Optional');
    return <String>[..._splitUnionBranches(inner), 'None'];
  }
  if (_startsWithGeneric(trimmed, 'Union')) {
    final String inner = _extractGenericInner(trimmed, 'Union');
    return _splitTopLevel(inner, ',').map((String s) => s.trim()).toList();
  }
  return _splitTopLevel(trimmed, '|').map((String s) => s.trim()).toList();
}

bool _isStrTypeName(String typeName) {
  final String lower = typeName.trim().toLowerCase();
  return lower == 'str' || lower == 'string';
}

bool _isForeignPathTypeName(String lower, {required bool isWindows}) {
  if (!isWindows && lower == 'windowspath') {
    return true;
  }
  if (isWindows && lower == 'posixpath') {
    return true;
  }
  return false;
}

bool _isPathTypeName(String typeName) {
  final String lower = typeName.trim().toLowerCase();
  return lower == 'path' ||
      lower == 'purepath' ||
      lower == 'pureposixpath' ||
      lower == 'purewindowspath' ||
      lower == 'posixpath' ||
      lower == 'windowspath' ||
      lower == 'directory' ||
      lower == 'file';
}

bool _isCallableTypeName(String typeName) {
  final String trimmed = typeName.trim();
  final String lower = trimmed.toLowerCase();
  return lower == 'callable' ||
      lower == 'function' ||
      _startsWithGeneric(trimmed, 'Callable') ||
      _startsWithGeneric(trimmed, 'callable');
}

bool _isSetType(String typeName) {
  final String trimmed = typeName.trim();
  return trimmed.toLowerCase() == 'set' ||
      _startsWithGeneric(trimmed, 'set') ||
      _startsWithGeneric(trimmed, 'Set') ||
      _startsWithGeneric(trimmed, 'frozenset');
}

String _extractSetInnerType(String typeName) {
  final String trimmed = typeName.trim();
  for (final String prefix in const <String>['set', 'Set', 'frozenset']) {
    if (_startsWithGeneric(trimmed, prefix)) {
      return _extractGenericInner(trimmed, prefix);
    }
  }
  return '';
}

bool _isDictType(String typeName) {
  final String trimmed = typeName.trim();
  return trimmed.toLowerCase() == 'dict' ||
      trimmed.toLowerCase() == 'map' ||
      _startsWithGeneric(trimmed, 'dict') ||
      _startsWithGeneric(trimmed, 'Dict') ||
      _startsWithGeneric(trimmed, 'Mapping') ||
      _startsWithGeneric(trimmed, 'Map');
}

(String?, String?) _extractDictInnerTypes(String typeName) {
  final String trimmed = typeName.trim();
  for (final String prefix in const <String>[
    'dict',
    'Dict',
    'Mapping',
    'Map',
  ]) {
    if (_startsWithGeneric(trimmed, prefix)) {
      final String inner = _extractGenericInner(trimmed, prefix);
      final List<String> parts = _splitTopLevel(inner, ',');
      if (parts.length == 2) {
        return (parts[0].trim(), parts[1].trim());
      }
      return (null, null);
    }
  }
  return (null, null);
}

String _resolveConfigPath(
  String rawPath, {
  String annotation = 'Path',
  required String configAbsPath,
  required bool isWindows,
}) {
  final String lower = annotation.trim().toLowerCase();
  if ((lower == 'purewindowspath' && !isWindows) ||
      (lower == 'pureposixpath' && isWindows)) {
    return rawPath;
  }
  if (configAbsPath.isEmpty || _isAbsoluteConfigPath(rawPath)) {
    return rawPath;
  }
  final String sep = isWindows ? '\\' : '/';
  final int lastSlash = configAbsPath.lastIndexOf('/');
  final int lastBackslash = configAbsPath.lastIndexOf('\\');
  final int idx = lastSlash > lastBackslash ? lastSlash : lastBackslash;
  if (idx < 0) {
    return rawPath;
  }
  final String baseDir = configAbsPath.substring(0, idx);
  if (baseDir.isEmpty) {
    return '$sep$rawPath';
  }
  return _normalizeJoinedPath('$baseDir$sep$rawPath', sep);
}

bool _isAbsoluteConfigPath(String path) {
  if (path.startsWith('/') || path.startsWith('\\')) {
    return true;
  }
  return path.length >= 3 &&
      path[1] == ':' &&
      (path[2] == '/' || path[2] == '\\');
}

String _normalizeJoinedPath(String path, String sep) {
  final bool leadingSlash = path.startsWith('/');
  final List<String> segments = path.split(RegExp(r'[/\\]+'));
  final List<String> out = <String>[];
  for (final String seg in segments) {
    if (seg.isEmpty || seg == '.') {
      continue;
    }
    if (seg == '..' && out.isNotEmpty && out.last != '..') {
      out.removeLast();
      continue;
    }
    out.add(seg);
  }
  final String joined = out.join(sep);
  return leadingSlash ? '$sep$joined' : joined;
}

bool _isNullTypeName(String typeName) {
  final String lower = typeName.trim().toLowerCase();
  return lower == 'none' || lower == 'nonetype' || lower == 'null';
}

bool _isUntypedAnnotation(String typeName) {
  final String lower = typeName.trim().toLowerCase();
  return lower == 'any' || lower == 'object' || lower == 'dynamic';
}

bool _isPrimitiveTypeName(String typeName) {
  final String lower = typeName.trim().toLowerCase();
  return lower == 'int' ||
      lower == 'str' ||
      lower == 'string' ||
      lower == 'float' ||
      lower == 'double' ||
      lower == 'num' ||
      lower == 'bool';
}

bool _isListType(String typeName) {
  final String trimmed = typeName.trim();
  return trimmed == 'list' ||
      trimmed == 'List' ||
      trimmed == 'Sequence' ||
      trimmed == 'tuple' ||
      trimmed == 'Tuple' ||
      _startsWithGeneric(trimmed, 'list') ||
      _startsWithGeneric(trimmed, 'List') ||
      _startsWithGeneric(trimmed, 'Sequence') ||
      _startsWithGeneric(trimmed, 'tuple') ||
      _startsWithGeneric(trimmed, 'Tuple');
}

String _extractListInnerType(String typeName) {
  final String trimmed = typeName.trim();
  for (final String prefix in const <String>[
    'list',
    'List',
    'Sequence',
    'tuple',
    'Tuple',
  ]) {
    if (_startsWithGeneric(trimmed, prefix)) {
      return _extractGenericInner(trimmed, prefix);
    }
  }
  return '';
}

bool _startsWithGeneric(String value, String prefix) {
  if (!value.startsWith(prefix)) {
    return false;
  }
  final String rest = value.substring(prefix.length).trim();
  return (rest.startsWith('[') && rest.endsWith(']')) ||
      (rest.startsWith('<') && rest.endsWith('>'));
}

String _extractGenericInner(String value, String prefix) {
  final String rest = value.substring(prefix.length).trim();
  return rest.substring(1, rest.length - 1).trim();
}

List<String> _splitTopLevel(String input, String delimiter) {
  final List<String> parts = <String>[];
  int depth = 0;
  int start = 0;
  for (int i = 0; i < input.length; i += 1) {
    final String ch = input[i];
    if (ch == '[' || ch == '<' || ch == '(') {
      depth += 1;
    } else if (ch == ']' || ch == '>' || ch == ')') {
      if (depth > 0) {
        depth -= 1;
      }
    } else if (depth == 0 && input.startsWith(delimiter, i)) {
      parts.add(input.substring(start, i));
      start = i + delimiter.length;
      i += delimiter.length - 1;
    }
  }
  parts.add(input.substring(start));
  return parts;
}
