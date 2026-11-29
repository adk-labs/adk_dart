/// Platform helpers for abstracting system time generation.
library;

import 'dart:async';

/// Signature for functions that return the current Unix timestamp in seconds.
typedef TimeProvider = double Function();

final Object _timeProviderZoneKey = Object();

double _defaultTimeProvider() {
  return DateTime.now().millisecondsSinceEpoch / 1000;
}

TimeProvider _timeProvider = _defaultTimeProvider;

/// Sets the provider used by [getTime].
void setTimeProvider(TimeProvider provider) {
  _timeProvider = provider;
}

/// Restores the default system time provider.
void resetTimeProvider() {
  _timeProvider = _defaultTimeProvider;
}

/// Runs [body] in a [Zone] where [getTime] and [getUtcNow] use [provider].
R runWithTimeProvider<R>(TimeProvider provider, R Function() body) {
  return runZoned(
    body,
    zoneValues: <Object?, Object?>{_timeProviderZoneKey: provider},
  );
}

/// Returns the current time in seconds since the Unix epoch.
double getTime() {
  final Object? scoped = Zone.current[_timeProviderZoneKey];
  if (scoped is TimeProvider) {
    return scoped();
  }
  return _timeProvider();
}

/// Returns the current UTC time derived from [getTime].
DateTime getUtcNow() {
  return DateTime.fromMicrosecondsSinceEpoch(
    (getTime() * Duration.microsecondsPerSecond).round(),
    isUtc: true,
  );
}
