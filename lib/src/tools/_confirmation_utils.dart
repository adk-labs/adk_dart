/// Shared helpers for evaluating `requireConfirmation` tool settings.
library;

import 'tool_context.dart';

bool _isTruthy(Object? value) {
  if (value == null || value == false) {
    return false;
  }
  if (value is num) {
    return value != 0;
  }
  if (value is String) {
    return value.isNotEmpty;
  }
  if (value is Iterable) {
    return value.isNotEmpty;
  }
  if (value is Map) {
    return value.isNotEmpty;
  }
  return true;
}

/// Evaluates a [requireConfirmation] bool, truthy value, or predicate
/// against [args] and [toolContext].
///
/// Matches Python's `check_require_confirmation`: if [requireConfirmation] is
/// a callable whose signature does not match the provided arguments, fails
/// closed (`true`) so execution pauses for confirmation instead of throwing.
Future<bool> evaluateRequireConfirmation(
  Object? requireConfirmation, {
  required Map<String, dynamic> args,
  required ToolContext toolContext,
}) async {
  if (requireConfirmation is bool) {
    return requireConfirmation;
  }
  if (requireConfirmation is! Function) {
    return _isTruthy(requireConfirmation);
  }

  final Map<Symbol, Object?> namedArgs = <Symbol, Object?>{
    for (final MapEntry<String, dynamic> entry in args.entries)
      Symbol(entry.key): entry.value,
  };
  final List<_ConfirmationInvocationPlan> plans =
      <_ConfirmationInvocationPlan>[
        _ConfirmationInvocationPlan(
          positional: const <Object?>[],
          named: <Symbol, Object?>{...namedArgs, #toolContext: toolContext},
        ),
        _ConfirmationInvocationPlan(
          positional: const <Object?>[],
          named: <Symbol, Object?>{...namedArgs, #tool_context: toolContext},
        ),
        _ConfirmationInvocationPlan(
          positional: const <Object?>[],
          named: namedArgs,
        ),
        _ConfirmationInvocationPlan(positional: <Object?>[args, toolContext]),
        _ConfirmationInvocationPlan(positional: <Object?>[args]),
        _ConfirmationInvocationPlan(
          positional: const <Object?>[],
          named: <Symbol, Object?>{#toolContext: toolContext},
        ),
        _ConfirmationInvocationPlan(
          positional: const <Object?>[],
          named: <Symbol, Object?>{#tool_context: toolContext},
        ),
        _ConfirmationInvocationPlan(positional: <Object?>[toolContext]),
        _ConfirmationInvocationPlan(positional: const <Object?>[]),
      ];

  for (final _ConfirmationInvocationPlan plan in plans) {
    try {
      final Object? value = Function.apply(
        requireConfirmation,
        plan.positional,
        plan.named,
      );
      final Object? resolved = value is Future ? await value : value;
      return _isTruthy(resolved);
    } on NoSuchMethodError {
      continue;
    } on TypeError {
      continue;
    }
  }
  return true;
}

class _ConfirmationInvocationPlan {
  _ConfirmationInvocationPlan({
    required this.positional,
    Map<Symbol, Object?>? named,
  }) : named = named ?? const <Symbol, Object?>{};

  final List<Object?> positional;
  final Map<Symbol, Object?> named;
}
