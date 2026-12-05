/// Shared Vertex AI `v1beta1` resource URI and LRO polling helpers.
library;

import 'dart:async';

/// Extracts the Google Cloud location segment from a Vertex AI [resourcePath].
String extractVertexLocationFromResource(
  String resourcePath, {
  String defaultLocation = 'us-central1',
}) {
  final RegExpMatch? match = RegExp(
    r'locations/([^/]+)',
  ).firstMatch(resourcePath);
  return match?.group(1) ?? defaultLocation;
}

/// Builds a Vertex AI `v1beta1` endpoint [Uri] for [resourcePath].
Uri buildVertexV1Beta1Uri(
  String resourcePath, {
  String? suffix,
  String? apiEndpoint,
}) {
  final String clean = resourcePath.startsWith('/')
      ? resourcePath.substring(1)
      : resourcePath;
  final String fullSuffix = suffix ?? '';
  final String? override = apiEndpoint?.trim();
  if (override != null && override.isNotEmpty) {
    if (override.startsWith('http://') || override.startsWith('https://')) {
      final String base = override.endsWith('/')
          ? override.substring(0, override.length - 1)
          : override;
      return Uri.parse('$base/v1beta1/$clean$fullSuffix');
    }
    return Uri.parse('https://$override/v1beta1/$clean$fullSuffix');
  }
  final String location = extractVertexLocationFromResource(clean);
  return Uri.parse(
    'https://$location-aiplatform.googleapis.com/v1beta1/$clean$fullSuffix',
  );
}

/// Polls a Vertex AI long-running operation until `done == true`.
Future<Map<String, Object?>> pollVertexLro({
  required Map<String, Object?> initialOperation,
  required Future<Map<String, Object?>> Function(Uri uri) getOperation,
  required Duration pollInterval,
  required Duration timeout,
  String? apiEndpoint,
  Object Function(String message)? errorBuilder,
}) async {
  Object buildError(String message) =>
      errorBuilder != null ? errorBuilder(message) : StateError(message);

  if (initialOperation['error'] != null) {
    throw buildError('Vertex AI LRO failed: ${initialOperation['error']}');
  }
  if (initialOperation['done'] == true) {
    return initialOperation;
  }
  final Object? opName = initialOperation['name'];
  if (opName is! String || !opName.contains('/operations/')) {
    return initialOperation;
  }
  final Stopwatch stopwatch = Stopwatch()..start();
  while (stopwatch.elapsed < timeout) {
    if (pollInterval > Duration.zero) {
      await Future<void>.delayed(pollInterval);
    }
    final Map<String, Object?> current = await getOperation(
      buildVertexV1Beta1Uri(opName, apiEndpoint: apiEndpoint),
    );
    if (current['error'] != null) {
      throw buildError('Vertex AI LRO failed: ${current['error']}');
    }
    if (current['done'] == true) {
      return current;
    }
  }
  throw TimeoutException(
    'Timed out waiting for Vertex AI operation $opName.',
    timeout,
  );
}
