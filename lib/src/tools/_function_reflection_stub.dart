/// Web/AOT-safe no-op stub for `FunctionTool` signature reflection.
library;

import '_function_reflection_types.dart';

/// Returns `null` on platforms without `dart:mirrors`.
String? reflectFunctionName(Function func) => null;

/// Returns `null` on platforms without `dart:mirrors`.
ReflectedFunctionSignature? reflectFunctionSignature({
  required Function func,
  required String? explicitName,
  required String description,
  required List<String> toolContextParamNames,
}) => null;
