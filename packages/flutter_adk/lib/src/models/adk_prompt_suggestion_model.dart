/// @docImport '../widgets/adk_prompt_suggestions_bar.dart';
library;

import 'package:flutter/widgets.dart';

/// A rich prompt suggestion chip model for [AdkPromptSuggestionsBar].
class const AdkPromptSuggestion({
  /// The full prompt string injected into the input bar upon selection.
  required final String text,

  /// Optional shorter label displayed on the chip (defaults to [text]).
  final String? label,

  /// Optional leading icon for visual categorization.
  final IconData? icon,

  /// Category or tag (e.g., 'coding', 'general', 'creative').
  final String? category,

  /// Additional metadata.
  final Map<String, dynamic> metadata = const <String, dynamic>{},
}) {
  /// Creates an [AdkPromptSuggestion].
  this;

  /// The label to display on screen.
  String get displayLabel => label ?? text;
}
