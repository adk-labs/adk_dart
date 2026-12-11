/// Experimental feature guards for A2A integration APIs.
library;

/// The default warning message for A2A experimental APIs.
const String a2aExperimentalDefaultMessage =
    'This A2A feature is experimental and may change or be removed in '
    'future versions without notice.';

/// The passthrough [value] marked as experimental.
///
/// Use this wrapper to make experimental API surfaces explicit at call sites.
@Deprecated(
  'a2aExperimental is deprecated and will be removed in a future release. '
  'Remove it, or gate an ADK feature with experimental(FeatureName.X).',
)
T a2aExperimental<T>(T value, {String? message}) {
  return value;
}
