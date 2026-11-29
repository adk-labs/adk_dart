/// Platform helpers for abstracting random number generation.
library;

import 'dart:async';
import 'dart:math';

/// Signature for functions that return a [Random] instance.
typedef RandomProvider = Random Function();

final Random _defaultRandom = Random();
final Object _randomProviderZoneKey = Object();

Random _defaultRandomProvider() => _defaultRandom;

RandomProvider _randomProvider = _defaultRandomProvider;

/// Sets the provider used by [getRandom].
void setRandomProvider(RandomProvider provider) {
  _randomProvider = provider;
}

/// Restores the default [Random] provider.
void resetRandomProvider() {
  _randomProvider = _defaultRandomProvider;
}

/// Runs [body] in a [Zone] where [getRandom] uses [provider].
R runWithRandomProvider<R>(RandomProvider provider, R Function() body) {
  return runZoned(
    body,
    zoneValues: <Object?, Object?>{_randomProviderZoneKey: provider},
  );
}

/// Returns a [Random] instance from the active provider.
Random getRandom() {
  final Object? scoped = Zone.current[_randomProviderZoneKey];
  if (scoped is RandomProvider) {
    return scoped();
  }
  return _randomProvider();
}
