/// Types for VM-reflected `FunctionTool` signatures and declarations.
library;

import '../models/llm_request.dart';

/// Metadata for a single reflected function parameter.
class ReflectedParameter {
  /// Creates metadata for a reflected parameter.
  const ReflectedParameter({
    required this.name,
    required this.isNamed,
    required this.isRequired,
    required this.isToolContext,
    required this.isInputStream,
    required this.schema,
    this.enumValues,
    this.itemEnumValues,
  });

  /// Declared Dart parameter name.
  final String name;

  /// Whether this parameter is a named parameter.
  final bool isNamed;

  /// Whether this parameter is mandatory when invoked by an LLM.
  final bool isRequired;

  /// Whether this parameter receives the injected `ToolContext`.
  final bool isToolContext;

  /// Whether this parameter receives the active `LiveRequestQueue`.
  final bool isInputStream;

  /// JSON Schema snippet for this parameter.
  final Map<String, dynamic> schema;

  /// Enum values when this parameter is a Dart [Enum].
  final List<Enum>? enumValues;

  /// Element enum values when this parameter is a collection of Dart [Enum]s.
  final List<Enum>? itemEnumValues;
}

/// Reflected function signature, JSON declaration, and enum lookup tables.
class ReflectedFunctionSignature {
  /// Creates a reflected function signature bundle.
  const ReflectedFunctionSignature({
    required this.inferredName,
    required this.parameters,
    required this.declaration,
    required this.enumValueLookup,
    required this.itemEnumValueLookup,
    this.isoDateTimeTypes = const <String, String>{},
  });

  /// Non-anonymous function name if available.
  final String? inferredName;

  /// Ordered parameter metadata in declaration order.
  final List<ReflectedParameter> parameters;

  /// Pure JSON-serializable [FunctionDeclaration] derived from the signature.
  final FunctionDeclaration declaration;

  /// Map of parameter name to Dart [Enum] values for direct coercion.
  final Map<String, List<Enum>> enumValueLookup;

  /// Map of parameter name to element Dart [Enum] values for array coercion.
  final Map<String, List<Enum>> itemEnumValueLookup;

  /// Map of parameter name to ISO 8601 temporal format (`'date-time'` or `'duration'`).
  final Map<String, String> isoDateTimeTypes;
}
