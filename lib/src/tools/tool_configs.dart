/// Base config container for tool implementations.
class BaseToolConfig({Map<String, Object?>? extras}) {
  /// Creates a base tool config.
  this;

  /// Extra implementation-specific configuration fields.
  final Map<String, Object?> extras = extras ?? <String, Object?>{};
}

/// Typed wrapper for tool argument configuration.
class ToolArgsConfig({Map<String, Object?>? values}) {
  /// Creates tool argument config values.
  this;

  /// Raw argument values keyed by name.
  final Map<String, Object?> values = values ?? <String, Object?>{};

  /// Returns one argument value by [key].
  Object? operator [](String key) => values[key];

  /// Encodes arguments for persistence.
  Map<String, Object?> toJson() => Map<String, Object?>.from(values);
}

/// Serialized tool declaration with optional argument config.
class ToolConfig({
  /// Tool name.
  required final String name,

  /// Optional argument configuration.
  final ToolArgsConfig? args,
}) {
  /// Creates a tool config payload.
  this;

  /// Decodes a tool config from JSON.
  factory fromJson(Map<String, Object?> json) {
    return ToolConfig(
      name: (json['name'] ?? '') as String,
      args: json['args'] is Map
          ? ToolArgsConfig(
              values: (json['args'] as Map).map(
                (Object? key, Object? value) => MapEntry('$key', value),
              ),
            )
          : null,
    );
  }

  /// Encodes this tool config for persistence.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'name': name,
      if (args != null) 'args': args!.toJson(),
    };
  }
}
