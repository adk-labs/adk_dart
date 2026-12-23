/// Validation helpers for opt-in SSE streaming evaluation runs.
library;

import '../features/_feature_registry.dart';

/// Rejects `enableSseStreaming: true` when progressive SSE streaming is disabled.
void validateEnableSseStreaming(bool enableSseStreaming) {
  if (enableSseStreaming &&
      !isFeatureEnabled(FeatureName.progressiveSseStreaming)) {
    throw ArgumentError(
      'enable_sse_streaming=true requires '
      'FeatureName.progressiveSseStreaming to be enabled; non-progressive '
      'SSE emits multiple non-partial usage events per model call.',
    );
  }
}
