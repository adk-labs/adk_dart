/// Template expansion helpers for agent instruction text.
library;

import '../agents/invocation_context.dart';
import '../agents/readonly_context.dart';
import '../sessions/state.dart';
import '../tools/load_artifacts_tool.dart';
import '../types/content.dart';

final RegExp _templatePattern = RegExp(r'(?<![\$\{\\]){+[^{}]*}+');
final RegExp _identifierPattern = RegExp(
  r'^[\p{L}_][\p{L}\p{N}_]*$',
  unicode: true,
);

/// The [template] string with session-state placeholders resolved.
///
/// Supports optional placeholders (`{name?}`) and artifact placeholders
/// (`{artifact.filename}`).
Future<String> injectSessionState(
  String template,
  ReadonlyContext readonlyContext,
) async {
  if (!template.contains('{')) {
    return template;
  }
  final InvocationContext invocationContext = readonlyContext.invocationContext;
  final List<RegExpMatch> matches = _templatePattern
      .allMatches(template)
      .toList(growable: false);
  if (matches.isEmpty) {
    return template;
  }

  final StringBuffer result = StringBuffer();
  int lastEnd = 0;
  for (final RegExpMatch match in matches) {
    result.write(template.substring(lastEnd, match.start));
    result.write(
      await _replaceTemplateMatch(match.group(0) ?? '', invocationContext),
    );
    lastEnd = match.end;
  }
  result.write(template.substring(lastEnd));
  return result.toString();
}

Future<String> _replaceTemplateMatch(
  String rawToken,
  InvocationContext invocationContext,
) async {
  String varName = rawToken
      .replaceFirst(RegExp(r'^\{+'), '')
      .replaceFirst(RegExp(r'\}+$'), '')
      .trim();
  bool optional = false;
  if (varName.endsWith('?')) {
    optional = true;
    varName = varName.substring(0, varName.length - 1);
  }

  if (varName.startsWith('artifact.')) {
    final String filename = varName.substring('artifact.'.length);
    if (invocationContext.artifactService == null) {
      throw StateError('Artifact service is not initialized.');
    }

    final Part? artifact = await invocationContext.loadArtifact(
      filename: filename,
    );
    if (artifact == null) {
      if (optional) {
        return '';
      }
      throw StateError(
        "Artifact '$filename' not found in agent '${invocationContext.agent.name}'.",
      );
    }
    return _artifactToText(artifact, filename);
  }

  if (!isValidStateName(varName)) {
    return rawToken;
  }

  if (invocationContext.session.state.containsKey(varName)) {
    final Object? value = invocationContext.session.state[varName];
    return value?.toString() ?? '';
  }

  if (optional) {
    return '';
  }
  throw StateError(
    "Context variable not found: `$varName` in agent '${invocationContext.agent.name}'.",
  );
}

String _artifactToText(Part artifact, String artifactName) {
  final Part safe = asSafePartForLlm(artifact, artifactName);
  if (safe.text != null) {
    return safe.text!;
  }
  if (artifact.fileData != null) {
    return artifact.fileData!.fileUri;
  }
  if (artifact.inlineData != null) {
    return 'inline_data:${artifact.inlineData!.mimeType}';
  }
  return safe.toString();
}

/// Whether [varName] is a valid state key reference.
///
/// Supported forms are `name`, `app:name`, `user:name`, and `temp:name`.
bool isValidStateName(String varName) {
  final List<String> parts = varName.split(':');
  if (parts.length == 1) {
    return _identifierPattern.hasMatch(varName);
  }

  if (parts.length == 2) {
    final String prefix = '${parts[0]}:';
    final bool validPrefix =
        prefix == State.appPrefix ||
        prefix == State.userPrefix ||
        prefix == State.tempPrefix;
    if (!validPrefix) {
      return false;
    }
    return _identifierPattern.hasMatch(parts[1]);
  }

  return false;
}
