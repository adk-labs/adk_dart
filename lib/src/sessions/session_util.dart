/// Shared utilities for session-state serialization and partitioning.
library;

import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../events/event.dart';
import 'state.dart';

/// Recursively coerces raw [Uint8List] byte buffers into JSON-compatible
/// strings (UTF-8 decoded when valid, or base64-encoded for binary bytes).
Object? coerceBytesForJson(Object? value) {
  if (value is Uint8List) {
    try {
      return utf8.decode(value);
    } on FormatException {
      return base64.encode(value);
    }
  }
  if (value is Map) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': coerceBytesForJson(entry.value),
    };
  }
  if (value is List) {
    return value.map(coerceBytesForJson).toList();
  }
  if (value is Set) {
    return value.map(coerceBytesForJson).toList();
  }
  return value;
}

/// Split representation of app, user, and session-scoped state entries.
class SessionStateDelta {
  /// Creates a session state delta container.
  SessionStateDelta({
    required this.app,
    required this.user,
    required this.session,
  });

  /// App-scoped state entries without [State.appPrefix].
  Map<String, Object?> app;

  /// User-scoped state entries without [State.userPrefix].
  Map<String, Object?> user;

  /// Session-scoped state entries without prefixed keys.
  Map<String, Object?> session;
}

/// Decodes [data] into a model using [fromJson].
///
/// Returns `null` when [data] is `null` or not a JSON object map.
T? decodeModel<T>(
  Object? data,
  T Function(Map<String, Object?> json) fromJson,
) {
  if (data == null) {
    return null;
  }
  if (data is Map<String, Object?>) {
    return fromJson(Map<String, Object?>.from(data));
  }
  if (data is Map) {
    final Map<String, Object?> normalized = data.map(
      (Object? key, Object? value) => MapEntry('$key', value),
    );
    return fromJson(normalized);
  }
  return null;
}

/// Splits a mixed [state] map into app, user, and session deltas.
SessionStateDelta extractStateDelta(Map<String, Object?>? state) {
  final Map<String, Object?> app = <String, Object?>{};
  final Map<String, Object?> user = <String, Object?>{};
  final Map<String, Object?> session = <String, Object?>{};

  if (state != null) {
    state.forEach((String key, Object? value) {
      if (key.startsWith(State.appPrefix)) {
        app[key.substring(State.appPrefix.length)] = value;
      } else if (key.startsWith(State.userPrefix)) {
        user[key.substring(State.userPrefix.length)] = value;
      } else if (!key.startsWith(State.tempPrefix)) {
        session[key] = value;
      }
    });
  }

  return SessionStateDelta(app: app, user: user, session: session);
}

/// Returns [state] without transient `temp:` entries.
Map<String, Object?> trimTempState(Map<String, Object?>? state) {
  if (state == null || state.isEmpty) {
    return <String, Object?>{};
  }
  return <String, Object?>{
    for (final MapEntry<String, Object?> entry in state.entries)
      if (!entry.key.startsWith(State.tempPrefix)) entry.key: entry.value,
  };
}

/// Recursively converts [value] into a JSON-serializable structure.
///
/// Objects that expose `toJson()` or `toMap()` are converted via those methods
/// before nested values are normalized.
Object? makeJsonSafeValue(Object? value) {
  if (value == null || value is bool || value is int || value is String) {
    return value;
  }
  if (value is double) {
    if (value.isNaN || value.isInfinite) {
      return null;
    }
    return value;
  }
  if (value is Uint8List) {
    return coerceBytesForJson(value);
  }
  if (value is DateTime) {
    return value.toIso8601String();
  }
  if (value is Uri) {
    return value.toString();
  }
  if (value is Enum) {
    return value.name;
  }
  if (value is Map) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': makeJsonSafeValue(entry.value),
    };
  }
  if (value is Iterable) {
    return value.map(makeJsonSafeValue).toList();
  }
  try {
    final Object? jsonValue = (value as dynamic).toJson();
    if (!identical(jsonValue, value)) {
      return makeJsonSafeValue(jsonValue);
    }
  } catch (_) {
    // Object does not provide `toJson()`.
  }
  try {
    final Object? mapValue = (value as dynamic).toMap();
    if (!identical(mapValue, value)) {
      return makeJsonSafeValue(mapValue);
    }
  } catch (_) {
    // Object does not provide `toMap()`.
  }
  return '$value';
}

/// Returns a copy of [state] with all values normalized via [makeJsonSafeValue].
Map<String, Object?> makeJsonSafeState(Map<String, Object?>? state) {
  if (state == null || state.isEmpty) {
    return <String, Object?>{};
  }
  return <String, Object?>{
    for (final MapEntry<String, Object?> entry in state.entries)
      entry.key: makeJsonSafeValue(entry.value),
  };
}

/// Extracts and JSON-normalizes app, user, and session state deltas.
SessionStateDelta extractJsonSafeStateDelta(Map<String, Object?>? stateDelta) {
  final SessionStateDelta delta = extractStateDelta(stateDelta);
  return SessionStateDelta(
    app: makeJsonSafeState(delta.app),
    user: makeJsonSafeState(delta.user),
    session: makeJsonSafeState(delta.session),
  );
}

/// Returns names of non-null fields on [event] that limited storage backends
/// (such as Vertex AI without `raw_event`) do not store natively.
Set<String> eventFieldsNotStored(Event event) {
  final Set<String> fields = <String>{};
  if (event.customMetadata != null && event.customMetadata!.isNotEmpty) {
    fields.add('customMetadata');
  }
  if (event.usageMetadata != null) {
    fields.add('usageMetadata');
  }
  if (event.cacheCreationTokenCount != null) {
    fields.add('cacheCreationTokenCount');
  }
  if (event.citationMetadata != null) {
    fields.add('citationMetadata');
  }
  if (event.groundingMetadata != null) {
    fields.add('groundingMetadata');
  }
  if (event.urlContextMetadata != null) {
    fields.add('urlContextMetadata');
  }
  if (event.cacheMetadata != null) {
    fields.add('cacheMetadata');
  }
  if (event.avgLogprobs != null) {
    fields.add('avgLogprobs');
  }
  if (event.logprobsResult != null) {
    fields.add('logprobsResult');
  }
  if (event.inputTranscription != null) {
    fields.add('inputTranscription');
  }
  if (event.outputTranscription != null) {
    fields.add('outputTranscription');
  }
  if (event.interactionId != null) {
    fields.add('interactionId');
  }
  if (event.environmentId != null) {
    fields.add('environmentId');
  }
  if (event.liveSessionId != null) {
    fields.add('liveSessionId');
  }
  if (event.liveSessionResumptionUpdate != null) {
    fields.add('liveSessionResumptionUpdate');
  }
  if (event.goAway != null) {
    fields.add('goAway');
  }
  if (event.voiceActivity != null) {
    fields.add('voiceActivity');
  }
  if (event.turnCompleteReason != null) {
    fields.add('turnCompleteReason');
  }
  if (event.interactionStatus != null) {
    fields.add('interactionStatus');
  }
  if (event.customFields.isNotEmpty) {
    fields.add('customFields');
  }
  return fields;
}

/// Logs a warning when [event] carries fields listed by [eventFieldsNotStored].
void warnEventFieldsNotStored(Event event, {String serviceName = ''}) {
  final Set<String> omitted = eventFieldsNotStored(event);
  if (omitted.isEmpty) {
    return;
  }
  final String prefix = serviceName.isEmpty ? '' : '$serviceName: ';
  developer.log(
    '${prefix}Persisting event ${event.id} without raw_event; the following '
    'fields are not stored natively: ${(omitted.toList()..sort()).join(', ')}',
    name: 'adk_dart.session_util',
    level: 900,
  );
}

/// Derives a collision-resistant execution/thread identifier scoped to
/// [appName], [userId], and [sessionId].
String deriveScopedSessionId(
  String appName,
  String userId,
  String sessionId,
) {
  final String encoded =
      '${appName.length}:$appName|'
      '${userId.length}:$userId|'
      '${sessionId.length}:$sessionId';
  return sha256.convert(utf8.encode(encoded)).toString();
}
