/// Session-state storage for session- and turn-scoped grounding facts.
library;

import '../../sessions/state.dart';
import 'types.dart';

const Map<FactScope, String> _factScopePrefixes = <FactScope, String>{
  FactScope.session: 'grounding:session_fact:',
  FactScope.turn: 'temp:grounding:turn_fact:',
};

/// Stored form of a fact: shared metadata once, then chunk texts.
class StoredFact {
  /// Creates a [StoredFact].
  StoredFact({
    required this.id,
    required List<String> chunks,
    this.title,
    this.link,
    Map<String, String>? attributes,
    this.seq = 0,
  }) : chunks = List<String>.unmodifiable(chunks),
       attributes = Map<String, String>.unmodifiable(
         attributes ?? const <String, String>{},
       );

  /// Creates a [StoredFact] from a [Fact] and its split [chunks].
  factory StoredFact.fromFact(Fact fact, List<FactChunk> chunks) {
    return StoredFact(
      id: fact.id,
      chunks: chunks.map((FactChunk c) => c.text).toList(growable: false),
      title: fact.title,
      link: fact.link,
      attributes: fact.attributes,
    );
  }

  /// Parses a [StoredFact] from a persisted JSON map, or returns `null` if invalid.
  static StoredFact? tryFromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final Object? rawId = raw['id'];
    final Object? rawChunks = raw['chunks'];
    if (rawId is! String || rawId.isEmpty || rawChunks is! List) {
      return null;
    }
    final List<String> parsedChunks = <String>[];
    for (final Object? item in rawChunks) {
      if (item is! String) {
        return null;
      }
      parsedChunks.add(item);
    }
    final Map<String, String> attrs = <String, String>{};
    final Object? rawAttrs = raw['attributes'];
    if (rawAttrs is Map) {
      rawAttrs.forEach((Object? k, Object? v) {
        if (k is String && v != null) {
          attrs[k] = '$v';
        }
      });
    }
    final Object? rawSeq = raw['seq'];
    return StoredFact(
      id: rawId,
      chunks: parsedChunks,
      title: raw['title'] as String?,
      link: raw['link'] as String?,
      attributes: attrs,
      seq: rawSeq is int ? rawSeq : (rawSeq is num ? rawSeq.toInt() : 0),
    );
  }

  /// Fact identifier.
  final String id;

  /// Split chunk texts.
  final List<String> chunks;

  /// Optional citation title.
  final String? title;

  /// Optional citation link.
  final String? link;

  /// Optional citation metadata attributes.
  final Map<String, String> attributes;

  /// Registration order within the scope, oldest first.
  final int seq;

  /// Returns a copy of this stored fact with an updated [seq].
  StoredFact copyWith({int? seq}) {
    return StoredFact(
      id: id,
      chunks: chunks,
      title: title,
      link: link,
      attributes: attributes,
      seq: seq ?? this.seq,
    );
  }

  /// Expands this stored fact back into [FactChunk] objects.
  List<FactChunk> toChunks() {
    return chunks
        .map(
          (String text) => FactChunk(
            text: text,
            title: title,
            link: link,
            attributes: attributes,
          ),
        )
        .toList(growable: false);
  }

  /// Serializes this stored fact to a JSON-safe map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'chunks': chunks.toList(growable: false),
      if (title != null) 'title': title,
      if (link != null) 'link': link,
      if (attributes.isNotEmpty)
        'attributes': Map<String, String>.from(attributes),
      if (seq != 0) 'seq': seq,
    };
  }
}

/// Returns a scope's facts, oldest first, skipping malformed entries.
List<StoredFact> loadFacts(State state, FactScope scope) {
  final String prefix = _factScopePrefixes[scope]!;
  final List<StoredFact> facts = <StoredFact>[];
  for (final MapEntry<String, Object?> entry in state.toDict().entries) {
    // Deleted facts leave null tombstones because session state cannot drop a key.
    if (!entry.key.startsWith(prefix) || entry.value == null) {
      continue;
    }
    final StoredFact? parsed = StoredFact.tryFromJson(entry.value);
    if (parsed != null) {
      facts.add(parsed);
    }
  }
  facts.sort((StoredFact a, StoredFact b) {
    final int seqCmp = a.seq.compareTo(b.seq);
    return seqCmp != 0 ? seqCmp : a.id.compareTo(b.id);
  });
  return facts;
}

/// Stores [fact] in [scope], evicting the scope's oldest facts past [maxChunks].
void addFact(
  State state,
  FactScope scope,
  StoredFact fact,
  int maxChunks,
) {
  final String prefix = _factScopePrefixes[scope]!;
  final List<StoredFact> others = loadFacts(
    state,
    scope,
  ).where((StoredFact f) => f.id != fact.id).toList(growable: false);
  int maxSeq = 0;
  for (final StoredFact item in others) {
    if (item.seq > maxSeq) {
      maxSeq = item.seq;
    }
  }
  state['$prefix${fact.id}'] = fact.copyWith(seq: maxSeq + 1).toJson();
  int total =
      fact.chunks.length +
      others.fold<int>(0, (int sum, StoredFact f) => sum + f.chunks.length);
  for (final StoredFact oldest in others) {
    if (total <= maxChunks) {
      break;
    }
    state['$prefix${oldest.id}'] = null;
    total -= oldest.chunks.length;
  }
}

/// Deletes [factId] from [scope]; returns whether it was present.
bool removeFact(State state, FactScope scope, String factId) {
  final String key = '${_factScopePrefixes[scope]!}$factId';
  final Object? value = state[key];
  if (value == null) {
    return false;
  }
  state[key] = null;
  return true;
}

/// Deletes every fact in [scope].
void clearStoredFacts(State state, FactScope scope) {
  final String prefix = _factScopePrefixes[scope]!;
  final List<String> keys = state
      .toDict()
      .entries
      .where(
        (MapEntry<String, Object?> e) =>
            e.key.startsWith(prefix) && e.value != null,
      )
      .map((MapEntry<String, Object?> e) => e.key)
      .toList(growable: false);
  for (final String key in keys) {
    state[key] = null;
  }
}
