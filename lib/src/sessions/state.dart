/// State wrapper that tracks value mutations as deltas.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

final Object _stateWriteTrackersZoneKey = Object();

/// Runs [body] while tracking state keys committed to [stateMap] across
/// awaited child runs in the same zone.
Future<T> runWithStateWriteTracking<T>(
  Map<String, Object?> stateMap,
  Future<T> Function(Set<String> writtenKeys) body,
) {
  final Set<String> writtenKeys = <String>{};
  final List<(Map<String, Object?>, Set<String>)> existing =
      (Zone.current[_stateWriteTrackersZoneKey]
          as List<(Map<String, Object?>, Set<String>)>?) ??
      const <(Map<String, Object?>, Set<String>)>[];
  final List<(Map<String, Object?>, Set<String>)> next =
      <(Map<String, Object?>, Set<String>)>[
        ...existing,
        (stateMap, writtenKeys),
      ];
  return runZoned(
    () => body(writtenKeys),
    zoneValues: <Object, Object?>{_stateWriteTrackersZoneKey: next},
  );
}

/// Records committed state [keys] for any active tracker bound to [stateMap].
void recordCommittedStateWriteKeys(
  Map<String, Object?> stateMap,
  Iterable<String> keys,
) {
  final List<(Map<String, Object?>, Set<String>)>? trackers =
      Zone.current[_stateWriteTrackersZoneKey]
          as List<(Map<String, Object?>, Set<String>)>?;
  if (trackers == null || trackers.isEmpty) {
    return;
  }
  for (final (Map<String, Object?> targetMap, Set<String> writtenKeys)
      in trackers) {
    if (identical(targetMap, stateMap)) {
      writtenKeys.addAll(keys);
    }
  }
}

/// Monotonic sequence counter shared across parallel tool [State] instances.
class StateWriteSequence {
  int _next = 0;

  /// Returns the next monotonic write sequence number.
  int next() => _next++;
}

class _StateAccesses {
  _StateAccesses(this.sequence);

  final StateWriteSequence sequence;
  final Map<String, (int, Object?)> writes = <String, (int, Object?)>{};
}

/// Map-like state container with change tracking.
class State extends MapBase<String, Object?> {
  /// Creates state from base [_value] and mutable [_delta] map.
  State({
    required this._value,
    required this._delta,
    this._schema,
  });

  /// Prefix used for app-scoped state keys.
  static const String appPrefix = 'app:';

  /// Prefix used for user-scoped state keys.
  static const String userPrefix = 'user:';

  /// Prefix used for transient state keys.
  static const String tempPrefix = 'temp:';

  final Map<String, Object?> _value;
  final Map<String, Object?> _delta;
  final Object? _schema;
  final Map<String, (Object?, Object?)> _snapshots =
      <String, (Object?, Object?)>{};
  final Set<String> _recordedNestedKeys = <String>{};
  final Set<String> _withdrawnNestedKeys = <String>{};
  final Set<String> _nonJsonNestedKeys = <String>{};
  final Set<String> _removedKeys = <String>{};
  final Map<String, Object?> _writtenValues = <String, Object?>{};
  _StateAccesses? _accesses;

  /// Attaches a shared [sequence] counter so writes record their temporal order.
  void trackWrites(StateWriteSequence sequence) {
    _accesses = _StateAccesses(sequence);
  }

  /// Returns a copy of tracked `(sequence, value)` writes, or `null` if untracked.
  Map<String, (int, Object?)>? snapshotTrackedWrites() {
    final _StateAccesses? accesses = _accesses;
    if (accesses == null) {
      return null;
    }
    return Map<String, (int, Object?)>.of(accesses.writes);
  }

  void _assign(Map<String, Object?> updates) {
    if (_schema != null) {
      for (final MapEntry<String, Object?> entry in updates.entries) {
        _validateStateEntry(_schema, entry.key, entry.value);
      }
    }
    final _StateAccesses? accesses = _accesses;
    for (final MapEntry<String, Object?> entry in updates.entries) {
      final String key = entry.key;
      final Object? value = entry.value;
      _removedKeys.remove(key);
      _value[key] = value;
      _delta[key] = value;
      _writtenValues[key] = value;
      _snapshots.remove(key);
      _recordedNestedKeys.remove(key);
      _withdrawnNestedKeys.remove(key);
      _nonJsonNestedKeys.remove(key);
      if (accesses != null) {
        accesses.writes[key] = (accesses.sequence.next(), value);
      }
    }
  }

  /// Optional schema used to validate unprefixed state mutations.
  Object? get schema => _schema;

  @override
  Object? operator [](Object? key) {
    if (key is! String || _removedKeys.contains(key)) {
      return null;
    }
    final Object? value = _delta.containsKey(key) ? _delta[key] : _value[key];
    if ((value is Map || value is List) && !_snapshots.containsKey(key)) {
      _takeSnapshot(key, value);
    }
    return value;
  }

  @override
  void operator []=(String key, Object? value) {
    _assign(<String, Object?>{key: value});
  }

  @override
  bool containsKey(Object? key) {
    if (key is! String || _removedKeys.contains(key)) {
      return false;
    }
    return _value.containsKey(key) || _delta.containsKey(key);
  }

  void _takeSnapshot(String key, Object? value) {
    _snapshots.remove(key);
    _withdrawnNestedKeys.remove(key);
    _nonJsonNestedKeys.remove(key);
    try {
      final Object? snapshot = _deepCopyContainer(
        value,
        <Object, Object?>{},
      );
      if (!_deepEquals(value, snapshot, <Object>{})) {
        return;
      }
      _snapshots[key] = (value, snapshot);
    } catch (_) {
      return;
    }
  }

  /// Records any in-place mutations made to `Map` or `List` containers
  /// previously read from this state into the pending delta.
  ///
  /// A changed container with no JSON form equal to it is not recorded, and
  /// one this state recorded earlier is withdrawn from the delta.
  void recordNestedWrites() {
    for (final MapEntry<String, (Object?, Object?)> entry
        in _snapshots.entries.toList(growable: false)) {
      final String key = entry.key;
      final (Object? handedOut, Object? snapshot) = entry.value;
      final Object? current;
      if (_delta.containsKey(key)) {
        current = _delta[key];
      } else if (_value.containsKey(key)) {
        current = _value[key];
      } else {
        _snapshots.remove(key);
        _recordedNestedKeys.remove(key);
        _withdrawnNestedKeys.remove(key);
        _nonJsonNestedKeys.remove(key);
        continue;
      }

      if (!identical(current, handedOut)) {
        _snapshots.remove(key);
        _recordedNestedKeys.remove(key);
        _withdrawnNestedKeys.remove(key);
        _nonJsonNestedKeys.remove(key);
        continue;
      }

      bool changed = false;
      try {
        changed = !_deepEquals(current, snapshot, <Object>{});
      } catch (_) {
        changed = true;
      }

      if (!changed && !_withdrawnNestedKeys.contains(key)) {
        _nonJsonNestedKeys.remove(key);
        continue;
      }
      if (!_equalsItsJsonForm(current)) {
        if (_recordedNestedKeys.remove(key) && _delta.containsKey(key)) {
          _withdrawnNestedKeys.add(key);
          _delta.remove(key);
          _writtenValues.remove(key);
          continue;
        }
        // Keep the snapshot so tracking resumes when this container becomes
        // JSON again. If it was explicitly assigned, snapshot it as-is so a
        // later mutation is compared against the current non-JSON value.
        if (_delta.containsKey(key)) {
          _takeSnapshot(key, current);
          continue;
        }
        if (!_nonJsonNestedKeys.contains(key) &&
            !_withdrawnNestedKeys.contains(key)) {
          _nonJsonNestedKeys.add(key);
        }
        continue;
      }
      _withdrawnNestedKeys.remove(key);
      _nonJsonNestedKeys.remove(key);
      if (!_delta.containsKey(key)) {
        _recordedNestedKeys.add(key);
      }
      _value[key] = current;
      _delta[key] = current;
      _writtenValues[key] = current;
      _takeSnapshot(key, current);
    }
  }

  @override
  void clear() {
    final List<String> currentKeys = keys.toList(growable: false);
    for (final String key in currentKeys) {
      remove(key);
    }
  }

  @override
  Iterable<String> get keys => <String>{
    ..._value.keys,
    ..._delta.keys,
  }.where((String key) => !_removedKeys.contains(key));

  @override
  Object? remove(Object? key) {
    if (key is! String || !containsKey(key)) {
      return null;
    }
    final Object? old = _delta.containsKey(key) ? _delta[key] : _value[key];
    _value.remove(key);
    _delta[key] = null;
    _writtenValues[key] = null;
    _removedKeys.add(key);
    _snapshots.remove(key);
    _recordedNestedKeys.remove(key);
    _withdrawnNestedKeys.remove(key);
    _nonJsonNestedKeys.remove(key);
    final _StateAccesses? accesses = _accesses;
    if (accesses != null) {
      accesses.writes[key] = (accesses.sequence.next(), null);
    }
    return old;
  }

  @override
  void addAll(Map<String, Object?> other) {
    updateFromDelta(other);
  }

  /// Whether any state changes are currently recorded in delta.
  bool hasDelta() {
    recordNestedWrites();
    return _delta.isNotEmpty;
  }

  /// Returns an existing value or sets [defaultValue] for missing [key].
  Object? setDefault(String key, [Object? defaultValue]) {
    return putIfAbsent(key, () => defaultValue);
  }

  /// Returns value for [key], or [defaultValue] when missing.
  Object? getValue(String key, [Object? defaultValue]) {
    if (!containsKey(key)) {
      return defaultValue;
    }
    return this[key];
  }

  /// Applies [delta] updates to this state.
  void updateFromDelta(Map<String, Object?> delta) {
    _assign(delta);
  }

  /// Drops pending deltas and snapshots superseded by a child run's writes.
  void dropSupersededDeltas(Iterable<String> keys) {
    final Set<String> keySet = keys.toSet();
    if (keySet.isNotEmpty) {
      for (final String k in _writtenValues.keys.toList(growable: false)) {
        if (!keySet.contains(k)) {
          continue;
        }
        final Object? written = _writtenValues[k];
        if (!_delta.containsKey(k) || !identical(_delta[k], written)) {
          _writtenValues.remove(k);
          continue;
        }
        if (!_value.containsKey(k) || !identical(_value[k], written)) {
          _delta.remove(k);
          _writtenValues.remove(k);
          _snapshots.remove(k);
          _recordedNestedKeys.remove(k);
          _withdrawnNestedKeys.remove(k);
          _nonJsonNestedKeys.remove(k);
          _removedKeys.remove(k);
        }
      }
    }
    for (final MapEntry<String, (Object?, Object?)> entry
        in _snapshots.entries.toList(growable: false)) {
      final String k = entry.key;
      final Object? handedOut = entry.value.$1;
      if (!_delta.containsKey(k) && !_value.containsKey(k)) {
        _snapshots.remove(k);
        _recordedNestedKeys.remove(k);
        _withdrawnNestedKeys.remove(k);
        _nonJsonNestedKeys.remove(k);
        continue;
      }
      final Object? current = _delta.containsKey(k) ? _delta[k] : _value[k];
      if (!identical(current, handedOut)) {
        _snapshots.remove(k);
        _recordedNestedKeys.remove(k);
        _withdrawnNestedKeys.remove(k);
        _nonJsonNestedKeys.remove(k);
      } else if (keySet.contains(k) &&
          _value.containsKey(k) &&
          identical(_value[k], current)) {
        _takeSnapshot(k, current);
      }
    }
  }

  /// Returns a merged map of base values and current delta without side effects.
  Map<String, Object?> toMap() {
    final Map<String, Object?> result = <String, Object?>{
      ..._value,
      ..._delta,
    };
    for (final String key in _removedKeys) {
      result.remove(key);
    }
    return result;
  }

  /// Alias of [toMap] for compatibility with Python naming.
  Map<String, Object?> toDict() => toMap();
}

void _validateStateEntry(Object? schema, String key, Object? value) {
  if (schema == null || key.contains(':')) {
    return;
  }

  if (schema is Function) {
    try {
      final Object? result = Function.apply(schema, <Object?>[key, value]);
      if (result == false) {
        throw StateSchemaError(
          "Value for '$key' does not satisfy state schema.",
        );
      }
    } on StateSchemaError {
      rethrow;
    } catch (error) {
      throw StateSchemaError(
        "Value for '$key' does not satisfy state schema: $error",
      );
    }
    return;
  }

  if (schema is Map) {
    final Map<Object?, Object?> fields =
        schema['properties'] is Map ? schema['properties'] as Map : schema;
    if (!fields.containsKey(key)) {
      final List<String> declared = fields.keys
          .map((Object? k) => '$k')
          .toList()
        ..sort();
      throw StateSchemaError(
        "Key '$key' is not declared in state schema. Declared fields: $declared",
      );
    }
    _validateValueAgainstSpec(key, value, fields[key]);
    return;
  }

  throw StateSchemaError(
    'Unsupported state schema type: ${schema.runtimeType}.',
  );
}

void _validateValueAgainstSpec(String key, Object? value, Object? spec) {
  if (spec == null) {
    return;
  }
  if (spec is Type) {
    if (!_matchesDartType(value, spec)) {
      throw StateSchemaError(
        "Value for '$key' does not match expected type $spec "
        '(got ${value.runtimeType}).',
      );
    }
    return;
  }
  if (spec is Function) {
    try {
      final Object? result = Function.apply(spec, <Object?>[value]);
      if (result == false) {
        throw StateSchemaError("Value for '$key' failed schema validation.");
      }
    } on StateSchemaError {
      rethrow;
    } catch (error) {
      throw StateSchemaError(
        "Value for '$key' failed schema validation: $error",
      );
    }
    return;
  }
  if (spec is Map) {
    final bool allowNull = spec['nullable'] == true;
    if (value == null) {
      if (allowNull ||
          spec['type'] == 'null' ||
          (spec['type'] is List && (spec['type'] as List).contains('null'))) {
        return;
      }
      if (spec.containsKey('type')) {
        throw StateSchemaError(
          "Value for '$key' cannot be null (expected ${spec['type']}).",
        );
      }
      return;
    }

    final Object? expectedType = spec['type'];
    if (expectedType != null) {
      final bool typeOk;
      if (expectedType is String) {
        typeOk = _matchesJsonSchemaType(value, expectedType);
      } else if (expectedType is List) {
        typeOk = expectedType.any(
          (Object? t) => t is String && _matchesJsonSchemaType(value, t),
        );
      } else if (expectedType is Type) {
        typeOk = _matchesDartType(value, expectedType);
      } else {
        typeOk = true;
      }
      if (!typeOk) {
        throw StateSchemaError(
          "Value for '$key' does not satisfy type '$expectedType' "
          '(got ${value.runtimeType}).',
        );
      }
    }

    final Object? enumValues = spec['enum'];
    if (enumValues is List && !enumValues.contains(value)) {
      throw StateSchemaError(
        "Value for '$key' must be one of $enumValues (got $value).",
      );
    }

    if (value is num) {
      final Object? minimum = spec['minimum'];
      if (minimum is num && value < minimum) {
        throw StateSchemaError(
          "Value for '$key' ($value) is less than minimum $minimum.",
        );
      }
      final Object? exclusiveMin = spec['exclusiveMinimum'];
      if (exclusiveMin is num && value <= exclusiveMin) {
        throw StateSchemaError(
          "Value for '$key' ($value) must be > $exclusiveMin.",
        );
      }
      final Object? maximum = spec['maximum'];
      if (maximum is num && value > maximum) {
        throw StateSchemaError(
          "Value for '$key' ($value) exceeds maximum $maximum.",
        );
      }
      final Object? exclusiveMax = spec['exclusiveMaximum'];
      if (exclusiveMax is num && value >= exclusiveMax) {
        throw StateSchemaError(
          "Value for '$key' ($value) must be < $exclusiveMax.",
        );
      }
    }

    if (value is String) {
      final Object? minLength = spec['minLength'];
      if (minLength is int && value.length < minLength) {
        throw StateSchemaError(
          "Value for '$key' length ${value.length} is less than minLength $minLength.",
        );
      }
      final Object? maxLength = spec['maxLength'];
      if (maxLength is int && value.length > maxLength) {
        throw StateSchemaError(
          "Value for '$key' length ${value.length} exceeds maxLength $maxLength.",
        );
      }
      final Object? pattern = spec['pattern'];
      if (pattern is String && !RegExp(pattern).hasMatch(value)) {
        throw StateSchemaError(
          "Value for '$key' does not match pattern '$pattern'.",
        );
      }
    }

    if (value is List) {
      final Object? minItems = spec['minItems'];
      if (minItems is int && value.length < minItems) {
        throw StateSchemaError(
          "Value for '$key' has ${value.length} items (minItems: $minItems).",
        );
      }
      final Object? maxItems = spec['maxItems'];
      if (maxItems is int && value.length > maxItems) {
        throw StateSchemaError(
          "Value for '$key' has ${value.length} items (maxItems: $maxItems).",
        );
      }
      final Object? itemSpec = spec['items'];
      if (itemSpec != null) {
        for (int i = 0; i < value.length; i += 1) {
          _validateValueAgainstSpec('$key[$i]', value[i], itemSpec);
        }
      }
    }

    if (value is Map) {
      final Object? requiredKeys = spec['required'];
      if (requiredKeys is List) {
        for (final Object? reqKey in requiredKeys) {
          if (!value.containsKey(reqKey)) {
            throw StateSchemaError(
              "Value for '$key' is missing required key '$reqKey'.",
            );
          }
        }
      }
      final Object? nestedProps = spec['properties'];
      if (nestedProps is Map) {
        final Object? additionalProperties = spec['additionalProperties'];
        for (final MapEntry<Object?, Object?> entry in value.entries) {
          final String childKey = '${entry.key}';
          if (nestedProps.containsKey(childKey)) {
            _validateValueAgainstSpec(
              '$key.$childKey',
              entry.value,
              nestedProps[childKey],
            );
          } else if (additionalProperties == false) {
            throw StateSchemaError(
              "Key '$childKey' is not allowed in '$key'.",
            );
          }
        }
      }
    }
  }
}

bool _matchesDartType(Object? value, Type expected) {
  if (expected == Object || expected == dynamic) {
    return value != null;
  }
  if (expected == int) {
    return value is int;
  }
  if (expected == double) {
    return value is double;
  }
  if (expected == num) {
    return value is num;
  }
  if (expected == String) {
    return value is String;
  }
  if (expected == bool) {
    return value is bool;
  }
  if (expected == List) {
    return value is List;
  }
  if (expected == Map) {
    return value is Map;
  }
  if (expected == Set) {
    return value is Set;
  }
  return value.runtimeType == expected;
}

bool _matchesJsonSchemaType(Object? value, String expectedType) =>
    switch (expectedType) {
      'string' => value is String,
      'integer' => value is int,
      'number' => value is num,
      'boolean' => value is bool,
      'array' => value is List,
      'object' => value is Map,
      'null' => value == null,
      _ => true,
    };

bool _equalsItsJsonForm(Object? value) {
  try {
    if (!_isStrictJsonValue(value, Set<Object>.identity())) {
      return false;
    }
    final Object? decoded = jsonDecode(jsonEncode(value));
    return _deepEquals(decoded, value, <Object>{});
  } catch (_) {
    return false;
  }
}

bool _isStrictJsonValue(Object? value, Set<Object> activeContainers) {
  if (value == null || value is bool || value is int || value is String) {
    return true;
  }
  if (value is double) {
    return !value.isNaN && !value.isInfinite;
  }
  if (value is List) {
    if (!activeContainers.add(value)) {
      return false;
    }
    try {
      for (final Object? item in value) {
        if (!_isStrictJsonValue(item, activeContainers)) {
          return false;
        }
      }
      return true;
    } finally {
      activeContainers.remove(value);
    }
  }
  if (value is Map) {
    if (!activeContainers.add(value)) {
      return false;
    }
    try {
      for (final MapEntry<Object?, Object?> entry in value.entries) {
        if (entry.key is! String ||
            !_isStrictJsonValue(entry.value, activeContainers)) {
          return false;
        }
      }
      return true;
    } finally {
      activeContainers.remove(value);
    }
  }
  return false;
}

Object? _deepCopyContainer(Object? value, Map<Object, Object?> seen) {
  if (value is Uint8List) {
    if (seen.containsKey(value)) {
      return seen[value];
    }
    final Uint8List copy = Uint8List.fromList(value);
    seen[value] = copy;
    return copy;
  }
  if (value is Map) {
    if (seen.containsKey(value)) {
      return seen[value];
    }
    final Map<Object?, Object?> copy = <Object?, Object?>{};
    seen[value] = copy;
    value.forEach((Object? key, Object? nested) {
      copy[_deepCopyContainer(key, seen)] = _deepCopyContainer(nested, seen);
    });
    return copy;
  }
  if (value is List) {
    if (seen.containsKey(value)) {
      return seen[value];
    }
    final List<Object?> copy = <Object?>[];
    seen[value] = copy;
    for (final Object? item in value) {
      copy.add(_deepCopyContainer(item, seen));
    }
    return copy;
  }
  if (value is Set) {
    if (seen.containsKey(value)) {
      return seen[value];
    }
    final Set<Object?> copy = <Object?>{};
    seen[value] = copy;
    for (final Object? item in value) {
      copy.add(_deepCopyContainer(item, seen));
    }
    return copy;
  }
  return value;
}

bool _deepEquals(Object? a, Object? b, Set<Object> activePairs) {
  if (identical(a, b)) {
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) {
      return false;
    }
    if (!activePairs.add(a)) {
      return true;
    }
    try {
      for (int i = 0; i < a.length; i += 1) {
        if (!_deepEquals(a[i], b[i], activePairs)) {
          return false;
        }
      }
      return true;
    } finally {
      activePairs.remove(a);
    }
  }
  if (a is Set && b is Set) {
    if (a.length != b.length) {
      return false;
    }
    if (!activePairs.add(a)) {
      return true;
    }
    try {
      for (final Object? item in a) {
        if (!b.any((Object? other) => _deepEquals(item, other, activePairs))) {
          return false;
        }
      }
      return true;
    } finally {
      activePairs.remove(a);
    }
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) {
      return false;
    }
    if (!activePairs.add(a)) {
      return true;
    }
    try {
      for (final Object? key in a.keys) {
        if (!b.containsKey(key) ||
            !_deepEquals(a[key], b[key], activePairs)) {
          return false;
        }
      }
      return true;
    } finally {
      activePairs.remove(a);
    }
  }
  return a == b;
}

/// Exception thrown when a state key or value violates a declared state schema.
class StateSchemaError implements Exception {
  /// Creates a [StateSchemaError] with [message].
  const StateSchemaError(this.message);

  /// Human-readable error message.
  final String message;

  @override
  String toString() => 'StateSchemaError: $message';
}
