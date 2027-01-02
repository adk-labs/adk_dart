/// Function-backed tool wrappers for runtime invocation.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import '../features/_feature_registry.dart';
import '../models/llm_request.dart';
import '_function_reflection_stub.dart'
    if (dart.library.mirrors) '_function_reflection_vm.dart'
    as function_reflection;
import '_function_reflection_types.dart';
import 'base_tool.dart';
import 'tool_context.dart';

/// Callback signature for dynamic confirmation requirements.
typedef ConfirmationPredicate =
    FutureOr<bool> Function(Map<String, dynamic> args);

/// Wraps a Dart callable as a runtime tool.
///
/// ```dart
/// final addTool = FunctionTool(
///   name: 'add_numbers',
///   description: 'Adds two integers together.',
///   func: ({required int a, required int b}) => {'sum': a + b},
/// );
/// ```
class FunctionTool extends BaseTool {
  /// Creates a function-backed tool.
  ///
  /// [requireConfirmation] accepts either `bool`, [ConfirmationPredicate], or
  /// a plain function returning a truthy value.
  FunctionTool({
    required this.func,
    String? name,
    String? description,
    this.requireConfirmation = false,
    List<String>? toolContextParamNames,
    FunctionDeclaration? declaration,
    super.behavior,
    super.responseScheduling,
  }) : _cachedDeclaration = declaration,
       _hasExplicitDeclaration = declaration != null,
       toolContextParamNames = _normalizeToolContextParamNames(
         toolContextParamNames,
       ),
       super(
         name:
             name ??
             function_reflection.reflectFunctionName(func) ??
             'function_tool',
         description: description ?? '',
       );

  /// Target function invoked when the tool is called.
  final Function func;

  /// Confirmation policy for this tool call.
  final Object requireConfirmation;

  /// Named parameter candidates used for [ToolContext] injection.
  ///
  /// The default name is `toolContext`; additional custom names can be
  /// provided to align with user-defined function signatures.
  final List<String> toolContextParamNames;

  final bool _hasExplicitDeclaration;
  FunctionDeclaration? _cachedDeclaration;
  ReflectedFunctionSignature? _reflectedSignature;
  bool _didReflectSignature = false;

  ReflectedFunctionSignature? _ensureReflectedSignature() {
    if (!_didReflectSignature) {
      _didReflectSignature = true;
      _reflectedSignature = function_reflection.reflectFunctionSignature(
        func: func,
        explicitName: name,
        description: description,
        toolContextParamNames: toolContextParamNames,
      );
    }
    return _reflectedSignature;
  }

  /// Returns a declaration derived from `declaration` or VM signature reflection.
  @override
  FunctionDeclaration? getDeclaration() {
    if (_cachedDeclaration == null) {
      if (!_hasExplicitDeclaration) {
        _cachedDeclaration = _ensureReflectedSignature()?.declaration;
      }
      _cachedDeclaration ??= FunctionDeclaration(
        name: name,
        description: description,
      );
    }
    return _cachedDeclaration!.copyWith();
  }

  @override
  Future<bool> checkRequireConfirmation(
    Map<String, dynamic> args,
    ToolContext toolContext,
  ) async {
    final FunctionDeclaration? declaration = getDeclaration();
    final Map<String, dynamic> processedArgs = preprocessArgs(
      args,
      declaration,
    );
    if (requireConfirmation is bool) {
      return requireConfirmation as bool;
    }
    if (requireConfirmation is Function) {
      final Map<String, dynamic> confirmationArgs =
          isFeatureEnabled(FeatureName.functionToolArgValidation)
              ? processedArgs
              : _enumMembersToValues(processedArgs);
      if (requireConfirmation is ConfirmationPredicate) {
        try {
          final FutureOr<bool> value =
              (requireConfirmation as ConfirmationPredicate)(confirmationArgs);
          return await value;
        } catch (_) {
          // Fail closed when confirmation predicate errors.
          return true;
        }
      }
      try {
        final Object? result = await _invokeFunction(
          target: requireConfirmation as Function,
          args: confirmationArgs,
          toolContext: toolContext,
        );
        return result == true;
      } catch (_) {
        // Fail closed when confirmation predicate errors.
        return true;
      }
    }
    return false;
  }

  /// Runs the wrapped function with argument-shape fallbacks.
  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final FunctionDeclaration? declaration = getDeclaration();
    final Map<String, dynamic> processedArgs = preprocessArgs(
      args,
      declaration,
    );
    if (declaration != null) {
      final Object? requiredRaw = declaration.parameters['required'];
      if (requiredRaw is List) {
        final List<String> missingParams = requiredRaw
            .map((Object? p) => '$p')
            .where((String p) => p.isNotEmpty && !processedArgs.containsKey(p))
            .toList();
        if (missingParams.isNotEmpty) {
          final String missingStr = missingParams.join('\n');
          return <String, Object>{
            'error':
                'Invoking `$name()` failed as the following mandatory input parameters are not present:\n$missingStr\nYou could retry calling this tool, but it is IMPORTANT for you to provide all the mandatory parameters.',
          };
        }
      }
    }

    if (declaration != null &&
        isFeatureEnabled(FeatureName.functionToolArgValidation)) {
      final String? validationError = _validateArgsAgainstDeclaration(
        processedArgs,
        declaration,
      );
      if (validationError != null) {
        return <String, Object>{'error': validationError};
      }
    }

    if (await checkRequireConfirmation(processedArgs, toolContext)) {
      final confirmation = toolContext.toolConfirmation;
      if (confirmation == null) {
        toolContext.requestConfirmation(
          hint: getConfirmationHint(processedArgs, toolContext),
        );
        toolContext.actions.skipSummarization = true;
        return <String, Object>{
          'error':
              'This tool call requires confirmation, please approve or reject.',
        };
      }

      if (confirmation.confirmed != true) {
        return <String, Object>{'error': 'This tool call is rejected.'};
      }
    }

    final Object? result = await _invokeCallable(
      prepareInvocationArgs(processedArgs),
      toolContext,
    );
    if (result is Stream && toolContext.invocationContext.liveRequestQueue == null) {
      final List<Object?> items = <Object?>[];
      await for (final Object? item in result) {
        items.add(item);
      }
      return <String, Object?>{'result': items};
    }
    return result;
  }

  /// Hook for subclasses to transform validated [args] immediately before
  /// invoking [func].
  Map<String, dynamic> prepareInvocationArgs(Map<String, dynamic> args) => args;

  /// Preprocesses raw tool [args] against [declaration] before execution.
  Map<String, dynamic> preprocessArgs(
    Map<String, dynamic> args, [
    FunctionDeclaration? declaration,
  ]) {
    return _preprocessArgs(args, declaration ?? getDeclaration());
  }

  Map<String, dynamic> _preprocessArgs(
    Map<String, dynamic> args,
    FunctionDeclaration? declaration,
  ) {
    if (declaration == null) {
      return args;
    }
    final Object? rawProps = declaration.parameters['properties'];
    if (rawProps is! Map) {
      return args;
    }
    final ReflectedFunctionSignature? reflected = _ensureReflectedSignature();
    final Map<String, dynamic> converted = Map<String, dynamic>.of(args);
    for (final MapEntry<Object?, Object?> entry in rawProps.entries) {
      final String paramName = entry.key.toString();
      if (!converted.containsKey(paramName)) {
        continue;
      }
      final Object? propSchema = entry.value;
      if (propSchema is! Map) {
        continue;
      }

      final Object? type = propSchema['type'];
      final Object? value = converted[paramName];
      final List<Enum>? reflectedEnum = reflected?.enumValueLookup[paramName];
      final Object? rawEnum =
          reflectedEnum ?? propSchema['enumValues'] ?? propSchema['enum'];
      if (rawEnum is List && value != null) {
        converted[paramName] = _coerceEnumValue(paramName, value, rawEnum);
        continue;
      }

      final String? isoFormat = reflected?.isoDateTimeTypes[paramName];
      if (isoFormat != null) {
        if (value is String) {
          final Object? parsed = _parseIso8601Argument(value, isoFormat);
          if (parsed != null) {
            converted[paramName] = parsed;
          } else {
            developer.log(
              "Failed to convert argument '$paramName' to $isoFormat: "
              "'$value'; passing it through unchanged.",
              name: 'google-adk',
              level: 900,
            );
          }
        }
        continue;
      }

      if (type == 'integer' && value is num) {
        if (value % 1 == 0) {
          converted[paramName] = value.toInt();
        } else {
          developer.log(
            "Argument '$paramName' is typed int but got non-integral $value; "
            "passing it through unchanged.",
            name: 'google-adk',
            level: 900,
          );
        }
      } else if (type == 'array') {
        final Object? items = propSchema['items'];
        final List<Enum>? reflectedItemEnum =
            reflected?.itemEnumValueLookup[paramName];
        final Object? rawItemEnum =
            reflectedItemEnum ??
            (items is Map ? (items['enumValues'] ?? items['enum']) : null);
        if (rawItemEnum is List && value is Iterable) {
          final List<Object?> coercedItems = <Object?>[];
          final List<Object?> invalidItems = <Object?>[];
          bool changed = false;
          for (final Object? item in value) {
            final ({Object? value, bool matched}) result = _tryCoerceEnumItem(
              item,
              rawItemEnum,
            );
            coercedItems.add(result.value);
            if (!identical(item, result.value)) {
              changed = true;
            }
            if (!result.matched) {
              invalidItems.add(item);
            }
          }
          if (invalidItems.isNotEmpty) {
            developer.log(
              "Argument '$paramName' contains values not in enum $rawItemEnum: "
              '$invalidItems; passing them through unchanged.',
              name: 'google-adk',
              level: 900,
            );
          }
          if (value is Set) {
            converted[paramName] = changed ? coercedItems.toSet() : value;
          } else {
            converted[paramName] = coercedItems;
          }
          continue;
        }
        final bool isIntArray = items is Map && items['type'] == 'integer';
        if (isIntArray && value is List) {
          final List<Object?> coercedItems = <Object?>[];
          final List<Object?> nonIntegralItems = <Object?>[];
          for (final Object? item in value) {
            if (item is num) {
              if (item % 1 == 0) {
                coercedItems.add(item.toInt());
              } else {
                nonIntegralItems.add(item);
                coercedItems.add(item);
              }
            } else {
              coercedItems.add(item);
            }
          }
          if (nonIntegralItems.isNotEmpty) {
            developer.log(
              "Argument '$paramName' is typed list[int] but contains non-integral "
              "$nonIntegralItems; passing through unchanged.",
              name: 'google-adk',
              level: 900,
            );
          }
          if (nonIntegralItems.isEmpty &&
              coercedItems.every((Object? e) => e is int)) {
            converted[paramName] = coercedItems.cast<int>();
          } else {
            converted[paramName] = coercedItems;
          }
        }
      }
    }
    return converted;
  }

  Object? _parseIso8601Argument(String raw, String format) {
    final String trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    if (format == 'date-time') {
      return DateTime.tryParse(trimmed);
    }
    if (format == 'duration') {
      return _parseIso8601Duration(trimmed);
    }
    return null;
  }

  Object? _coerceEnumValue(
    String paramName,
    Object? value,
    List<Object?> enumList,
  ) {
    final ({Object? value, bool matched}) result = _tryCoerceEnumItem(
      value,
      enumList,
    );
    if (result.matched) {
      return result.value;
    }
    developer.log(
      "Argument '$paramName' is not a value of enum $enumList: $value; "
      'passing it through unchanged.',
      name: 'google-adk',
      level: 900,
    );
    return value;
  }

  ({Object? value, bool matched}) _tryCoerceEnumItem(
    Object? value,
    List<Object?> enumList,
  ) {
    if (enumList.contains(value)) {
      return (value: value, matched: true);
    }
    for (final Object? candidate in enumList) {
      if (candidate is Enum) {
        if (candidate == value || candidate.name == value) {
          return (value: candidate, matched: true);
        }
        try {
          final Object? customValue = (candidate as dynamic).value;
          if (customValue == value ||
              (value is String &&
                  customValue is! String &&
                  jsonEncode(customValue) == value)) {
            return (value: candidate, matched: true);
          }
        } catch (_) {}
      } else if (candidate is int &&
          value is num &&
          value % 1 == 0 &&
          value.toInt() == candidate) {
        return (value: candidate, matched: true);
      } else if (value is String && candidate is! String) {
        try {
          if (jsonEncode(candidate) == value) {
            return (value: candidate, matched: true);
          }
        } catch (_) {}
      }
    }
    return (value: value, matched: false);
  }

  static Object? _enumMemberToValue(Enum item) {
    try {
      return (item as dynamic).value;
    } catch (_) {
      return item.name;
    }
  }

  /// Converts [Enum] members in [args] (top-level or in a `List`/`Set`) back
  /// to their wire values.
  static Map<String, dynamic> enumMembersToValues(Map<String, dynamic> args) =>
      _enumMembersToValues(args);

  static Map<String, dynamic> _enumMembersToValues(Map<String, dynamic> args) {
    final Map<String, dynamic> converted = <String, dynamic>{};
    for (final MapEntry<String, dynamic> entry in args.entries) {
      final Object? val = entry.value;
      if (val is Enum) {
        converted[entry.key] = _enumMemberToValue(val);
      } else if (val is List) {
        converted[entry.key] = <Object?>[
          for (final Object? item in val)
            if (item is Enum) _enumMemberToValue(item) else item,
        ];
      } else if (val is Set) {
        converted[entry.key] = <Object?>{
          for (final Object? item in val)
            if (item is Enum) _enumMemberToValue(item) else item,
        };
      } else {
        converted[entry.key] = val;
      }
    }
    return converted;
  }

  /// Whether [func]'s static signature returns a [Stream].
  bool get isStreamingFunction {
    final String sig = func.runtimeType.toString();
    final int arrowIndex = sig.lastIndexOf('=>');
    if (arrowIndex < 0) {
      return false;
    }
    final String returnType = sig.substring(arrowIndex + 2).trim();
    return returnType == 'Stream' || returnType.startsWith('Stream<');
  }

  /// Whether [func]'s signature declares an `inputStream` parameter.
  bool get acceptsInputStream {
    final String sig = func.runtimeType.toString();
    return RegExp(r'\binputStream\b').hasMatch(sig);
  }

  /// Resolves the active streaming tool for [toolContext] by checking
  /// [ToolContext.functionCallId] first and falling back to [name].
  Object? resolveActiveStreamingTool(ToolContext toolContext) {
    final Map<String, dynamic>? activeStreamingTools =
        toolContext.invocationContext.activeStreamingTools;
    if (activeStreamingTools == null || activeStreamingTools.isEmpty) {
      return null;
    }
    final String? callId = toolContext.functionCallId;
    if (callId != null && activeStreamingTools.containsKey(callId)) {
      return activeStreamingTools[callId];
    }
    return activeStreamingTools[name];
  }

  Object? _extractActiveInputStream(ToolContext? toolContext) {
    if (toolContext == null) {
      return null;
    }
    // In live mode (bidirectional streaming), each function call gets its own
    // dedicated stream registered in activeBackgroundTools keyed by call id.
    final String? callId = toolContext.functionCallId;
    if (callId != null && callId.isNotEmpty) {
      final Object? backgroundStream = toolContext
          .invocationContext
          .activeBackgroundTools[callId]
          ?.inputStream;
      if (backgroundStream != null) {
        return backgroundStream;
      }
    }
    final dynamic activeTool = resolveActiveStreamingTool(toolContext);
    if (activeTool == null) {
      return null;
    }
    try {
      return activeTool.stream;
    } catch (_) {
      return null;
    }
  }

  Future<Object?> _invokeCallable(
    Map<String, dynamic> args,
    ToolContext toolContext,
  ) async {
    final Map<String, dynamic>? activeStreamingTools =
        toolContext.invocationContext.activeStreamingTools;
    if (activeStreamingTools != null && activeStreamingTools.isNotEmpty) {
      final Object? activeTool = resolveActiveStreamingTool(toolContext);
      if (activeTool != null) {
        final String? callId = toolContext.functionCallId;
        if (callId != null && !activeStreamingTools.containsKey(callId)) {
          activeStreamingTools[callId] = activeTool;
        }
        if (!activeStreamingTools.containsKey(name)) {
          activeStreamingTools[name] = activeTool;
        }
      }
    }
    final Object? value = await _invokeFunction(
      target: func,
      args: args,
      toolContext: toolContext,
    );
    return value;
  }

  @override
  String? detectErrorInResponse(Object? response) {
    if (response is Map && response['error'] != null) {
      return 'TOOL_ERROR';
    }
    return null;
  }

  Future<Object?> _invokeFunction({
    required Function target,
    required Map<String, dynamic> args,
    required ToolContext? toolContext,
  }) async {
    final Object? activeStream = _extractActiveInputStream(toolContext);
    final List<Map<Symbol, Object?>> toolContextNamedVariants =
        _toolContextNamedVariants(toolContext);
    final InvocationPlan? reflectedPlan = _buildReflectedInvocationPlan(
      args: args,
      toolContext: toolContext,
      activeStream: activeStream,
    );
    final List<InvocationPlan> plans = <InvocationPlan>[
      ?reflectedPlan,
      if (activeStream != null) ...<InvocationPlan>[
        for (final Map<Symbol, Object?> variant in toolContextNamedVariants)
          InvocationPlan(
            positional: const <Object?>[],
            named: <Symbol, Object?>{
              ..._namedArgs(args),
              #inputStream: activeStream,
              ...variant,
            },
          ),
        InvocationPlan(
          positional: const <Object?>[],
          named: <Symbol, Object?>{
            ..._namedArgs(args),
            #inputStream: activeStream,
          },
        ),
      ],
      for (final Map<Symbol, Object?> variant in toolContextNamedVariants)
        InvocationPlan(
          positional: const <Object?>[],
          named: <Symbol, Object?>{..._namedArgs(args), ...variant},
        ),
      InvocationPlan(positional: const <Object?>[], named: _namedArgs(args)),
      for (final Map<Symbol, Object?> variant in toolContextNamedVariants)
        InvocationPlan(positional: args.values.toList(), named: variant),
      InvocationPlan(positional: args.values.toList()),
      InvocationPlan(
        positional: toolContext == null
            ? <Object?>[args]
            : <Object?>[args, toolContext],
      ),
      InvocationPlan(positional: <Object?>[args]),
      if (toolContext != null)
        InvocationPlan(positional: <Object?>[toolContext]),
      InvocationPlan(positional: const <Object?>[]),
    ];

    Object? lastInvocationError;
    for (final InvocationPlan plan in plans) {
      try {
        final Object? result = Function.apply(
          target,
          plan.positional,
          plan.named,
        );
        if (result is Future<Object?>) {
          return await result;
        }
        if (result is Future) {
          return await result;
        }
        return result;
      } catch (error, stackTrace) {
        if (_isInvocationShapeError(error, stackTrace)) {
          lastInvocationError = error;
          continue;
        }
        Error.throwWithStackTrace(error, stackTrace);
      }
    }

    throw StateError(
      'Failed to invoke function tool `$name` with args `$args`: '
      '$lastInvocationError',
    );
  }

  InvocationPlan? _buildReflectedInvocationPlan({
    required Map<String, dynamic> args,
    required ToolContext? toolContext,
    required Object? activeStream,
  }) {
    final ReflectedFunctionSignature? reflected = _ensureReflectedSignature();
    if (reflected == null) {
      return null;
    }
    final List<Object?> positional = <Object?>[];
    final Map<Symbol, Object?> named = <Symbol, Object?>{};
    bool hitMissingOptionalPositional = false;

    for (final ReflectedParameter param in reflected.parameters) {
      if (param.isToolContext) {
        if (param.isNamed) {
          if (toolContext != null) {
            named[Symbol(param.name)] = toolContext;
          }
        } else if (!hitMissingOptionalPositional) {
          if (toolContext != null || !param.isRequired) {
            positional.add(toolContext);
          } else {
            hitMissingOptionalPositional = true;
          }
        }
        continue;
      }

      if (param.isInputStream) {
        if (param.isNamed) {
          if (activeStream != null) {
            named[Symbol(param.name)] = activeStream;
          }
        } else if (!hitMissingOptionalPositional) {
          if (activeStream != null) {
            positional.add(activeStream);
          } else if (!param.isRequired) {
            hitMissingOptionalPositional = true;
          }
        }
        continue;
      }

      if (param.isNamed) {
        if (args.containsKey(param.name)) {
          named[Symbol(param.name)] = args[param.name];
        }
      } else if (!hitMissingOptionalPositional) {
        if (args.containsKey(param.name)) {
          positional.add(args[param.name]);
        } else if (!param.isRequired) {
          hitMissingOptionalPositional = true;
        } else {
          positional.add(null);
        }
      }
    }

    return InvocationPlan(positional: positional, named: named);
  }

  Map<Symbol, Object?> _namedArgs(Map<String, dynamic> args) {
    return <Symbol, Object?>{
      for (final MapEntry<String, dynamic> entry in args.entries)
        Symbol(entry.key): entry.value,
    };
  }

  List<Map<Symbol, Object?>> _toolContextNamedVariants(
    ToolContext? toolContext,
  ) {
    if (toolContext == null) {
      return const <Map<Symbol, Object?>>[];
    }
    return <Map<Symbol, Object?>>[
      for (final String name in toolContextParamNames)
        <Symbol, Object?>{Symbol(name): toolContext},
    ];
  }

  bool _isInvocationShapeError(Object error, StackTrace stackTrace) {
    if (error is! NoSuchMethodError &&
        error is! ArgumentError &&
        error is! TypeError) {
      return false;
    }
    for (final String rawLine in stackTrace.toString().split('\n')) {
      final String frame = rawLine.trim();
      if (frame.isEmpty ||
          frame.contains('errors_patch.dart') ||
          frame.contains('_TypeError._throwNew')) {
        continue;
      }
      if (error is NoSuchMethodError) {
        return frame.contains('Function._apply') ||
            frame.contains('Function.apply') ||
            frame.contains('function_patch') ||
            frame.contains('noSuchMethod');
      }
      return frame.contains('Function._apply') ||
          frame.contains('Function.apply') ||
          frame.contains('function_patch');
    }
    return false;
  }

  String? _validateArgsAgainstDeclaration(
    Map<String, dynamic> args,
    FunctionDeclaration declaration,
  ) {
    final Object? rawProps = declaration.parameters['properties'];
    if (rawProps is! Map) {
      return null;
    }
    final ReflectedFunctionSignature? reflected = _ensureReflectedSignature();
    for (final MapEntry<String, dynamic> entry in args.entries) {
      final Object? propSchema = rawProps[entry.key];
      if (propSchema is! Map) {
        continue;
      }
      final Object? expectedType = propSchema['type'];
      final Object? value = entry.value;
      if (value == null) {
        continue;
      }
      if (expectedType == 'string' && value is! String) {
        final Object? format =
            propSchema['format'] ?? reflected?.isoDateTimeTypes[entry.key];
        final bool isDateTime = value is DateTime && format == 'date-time';
        final bool isDuration = value is Duration && format == 'duration';
        final bool isEnum =
            value is Enum &&
            (propSchema['enum'] != null ||
                propSchema['enumValues'] != null ||
                (reflected?.enumValueLookup.containsKey(entry.key) ?? false));
        if (!isDateTime && !isDuration && !isEnum) {
          return "Invalid argument '${entry.key}': expected string, got ${value.runtimeType}.";
        }
      }
      if (expectedType == 'integer' && value is! int) {
        return "Invalid argument '${entry.key}': expected integer, got ${value.runtimeType}.";
      }
      if (expectedType == 'number' && value is! num) {
        return "Invalid argument '${entry.key}': expected number, got ${value.runtimeType}.";
      }
      if (expectedType == 'boolean' && value is! bool) {
        return "Invalid argument '${entry.key}': expected boolean, got ${value.runtimeType}.";
      }
      if (expectedType == 'array' && value is! List) {
        final Object? items = propSchema['items'];
        final bool isEnumSet =
            value is Set &&
            ((reflected?.itemEnumValueLookup.containsKey(entry.key) ?? false) ||
                (items is Map &&
                    (items['enumValues'] != null || items['enum'] != null)));
        if (!isEnumSet) {
          return "Invalid argument '${entry.key}': expected array, got ${value.runtimeType}.";
        }
      }
      if (expectedType == 'object' && value is! Map) {
        return "Invalid argument '${entry.key}': expected object, got ${value.runtimeType}.";
      }
    }
    return null;
  }

  static List<String> _normalizeToolContextParamNames(List<String>? names) {
    final List<String> candidates = <String>['toolContext', ...?names];
    final Set<String> seen = <String>{};
    final List<String> normalized = <String>[];
    for (final String name in candidates) {
      final String trimmed = name.trim();
      if (trimmed.isEmpty || !seen.add(trimmed)) {
        continue;
      }
      normalized.add(trimmed);
    }
    return normalized;
  }
}

/// One invocation strategy used to call flexible user functions.
class InvocationPlan {
  /// Creates a function invocation plan with positional and named arguments.
  InvocationPlan({required this.positional, Map<Symbol, Object?>? named})
    : named = named ?? const <Symbol, Object?>{};

  /// Positional arguments supplied to [Function.apply].
  final List<Object?> positional;

  /// Named arguments supplied to [Function.apply].
  final Map<Symbol, Object?> named;
}

final RegExp _iso8601DurationPattern = RegExp(
  r'^([+-])?P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?)?$',
);

Duration? _parseIso8601Duration(String input) {
  final Match? match = _iso8601DurationPattern.firstMatch(input);
  if (match == null) {
    return null;
  }
  final String? weeksStr = match.group(2);
  final String? daysStr = match.group(3);
  final String? hoursStr = match.group(4);
  final String? minutesStr = match.group(5);
  final String? secondsStr = match.group(6);
  if (weeksStr == null &&
      daysStr == null &&
      hoursStr == null &&
      minutesStr == null &&
      secondsStr == null) {
    return null;
  }
  if (input.endsWith('T')) {
    return null;
  }
  final int sign = match.group(1) == '-' ? -1 : 1;
  final int weeks = weeksStr == null ? 0 : int.parse(weeksStr);
  final int days = daysStr == null ? 0 : int.parse(daysStr);
  final int hours = hoursStr == null ? 0 : int.parse(hoursStr);
  final int minutes = minutesStr == null ? 0 : int.parse(minutesStr);
  final double seconds = secondsStr == null ? 0.0 : double.parse(secondsStr);
  final int totalMicroseconds =
      ((weeks * 7 + days) * Duration.microsecondsPerDay) +
      (hours * Duration.microsecondsPerHour) +
      (minutes * Duration.microsecondsPerMinute) +
      (seconds * Duration.microsecondsPerSecond).round();
  return Duration(microseconds: sign * totalMicroseconds);
}
