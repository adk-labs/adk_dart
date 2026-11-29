/// Vertex code interpreter-backed code execution implementation.
library;

import 'dart:async';
import 'dart:convert';

import '../agents/invocation_context.dart';
import 'base_code_executor.dart';
import 'code_execution_utils.dart';

const List<String> _supportedImageTypes = <String>['png', 'jpg', 'jpeg'];
const List<String> _supportedDataFileTypes = <String>['csv'];

const String _importedLibraries = '''
import io
import math
import re

import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
import scipy


def crop(s: str, max_chars: int = 64) -> str:
  return s[: max_chars - 3] + '...' if len(s) > max_chars else s


def explore_df(df: pd.DataFrame) -> None:
  with pd.option_context('display.max_columns', None, 'display.expand_frame_repr', False):
    df_dtypes = df.dtypes
    df_nulls = (len(df) - df.isnull().sum()).apply(lambda x: f'{x} / {df.shape[0]} non-null')
    df_unique_count = df.apply(lambda x: len(x.unique()))
    df_unique = df.apply(lambda x: crop(str(list(x.unique()))))
    df_info = pd.concat((
      df_dtypes.rename('Dtype'),
      df_nulls.rename('Non-Null Count'),
      df_unique_count.rename('Unique Values Count'),
      df_unique.rename('Unique Values')
    ), axis=1)
    df_info.index.name = 'Columns'
    print(f'Total rows: {df.shape[0]}\\nTotal columns: {df.shape[1]}\\n\\n{df_info}')
''';

/// Client interface for Vertex code interpreter execution.
abstract class VertexCodeInterpreterClient {
  /// Executes [code] with optional [inputFiles] and [sessionId].
  Future<Map<String, Object?>> execute({
    required String code,
    List<CodeExecutionFile>? inputFiles,
    String? sessionId,
  });
}

/// Code executor that uses Vertex code interpreter.
@Deprecated(
  'VertexAiCodeExecutor is deprecated because Vertex AI Code Interpreter '
  'extension is being deprecated. Please use AgentEngineSandboxCodeExecutor '
  'instead.',
)
class VertexAiCodeExecutor extends BaseCodeExecutor {
  /// Creates a Vertex AI code executor.
  VertexAiCodeExecutor({
    this.resourceName,
    VertexCodeInterpreterClient? client,
    super.optimizeDataFile = false,
    super.stateful = false,
    super.errorRetryAttempts = 2,
    super.codeBlockDelimiters,
    super.executionResultDelimiters,
    super.timeoutSeconds,
  }) : _client = client;

  /// Optional Vertex resource name.
  final String? resourceName;
  final VertexCodeInterpreterClient? _client;

  /// Executes a raw command.
  @override
  Future<CodeExecutionResult> execute(CodeExecutionRequest request) async {
    final Map<String, Object?> response = await _executeCodeInterpreter(
      _getCodeWithImports(request.command),
    );
    return _parseInterpreterResponse(response);
  }

  /// Executes code with optional input files and execution session.
  @override
  Future<CodeExecutionResult> executeCode(
    InvocationContext invocationContext,
    CodeExecutionInput codeExecutionInput,
  ) async {
    for (final CodeExecutionFile inputFile in codeExecutionInput.inputFiles) {
      _validateRelativeFileName(inputFile.name);
    }

    final Map<String, Object?> response = await _executeCodeInterpreter(
      _getCodeWithImports(codeExecutionInput.code),
      codeExecutionInput.inputFiles,
      codeExecutionInput.executionId,
    );
    return _parseInterpreterResponse(response);
  }

  Future<Map<String, Object?>> _executeCodeInterpreter(
    String code, [
    List<CodeExecutionFile>? inputFiles,
    String? sessionId,
  ]) async {
    final VertexCodeInterpreterClient? client = _client;
    if (client == null) {
      throw StateError('VertexCodeInterpreterClient is not configured.');
    }
    return client.execute(
      code: code,
      inputFiles: inputFiles,
      sessionId: sessionId,
    );
  }

  CodeExecutionResult _parseInterpreterResponse(Map<String, Object?> response) {
    final String stdout = _asString(response['execution_result']);
    final String stderr = _asString(response['execution_error']);

    final List<CodeExecutionFile> savedFiles = <CodeExecutionFile>[];
    final List<Object?> outputFiles = _asObjectList(response['output_files']);
    for (final Object? outputFile in outputFiles) {
      final Map<String, Object?> output = _asMap(outputFile);
      final String fileName = _asString(output['name']);
      final Object contents = output['contents'] ?? <int>[];
      final String explicitMimeType = _asString(output['mimeType']);
      final String mimeType = explicitMimeType.isEmpty
          ? _detectMimeType(fileName)
          : explicitMimeType;
      savedFiles.add(
        CodeExecutionFile(
          name: fileName,
          content: contents,
          mimeType: mimeType,
        ),
      );
    }

    return CodeExecutionResult(
      stdout: stdout,
      stderr: stderr,
      outputFiles: savedFiles,
    );
  }

  String _getCodeWithImports(String code) {
    return '\n$_importedLibraries\n\n$code\n';
  }

  String _detectMimeType(String fileName) {
    final String extension = fileName.contains('.')
        ? fileName.split('.').last.toLowerCase()
        : '';
    if (_supportedImageTypes.contains(extension)) {
      return 'image/$extension';
    }
    if (_supportedDataFileTypes.contains(extension)) {
      return 'text/$extension';
    }
    if (extension == 'txt') {
      return 'text/plain';
    }
    if (extension == 'json') {
      return 'application/json';
    }
    if (extension == 'html') {
      return 'text/html';
    }
    return 'application/octet-stream';
  }
}

void _validateRelativeFileName(String rawName) {
  final String normalized = rawName.replaceAll('\\', '/').trim();
  if (normalized.isEmpty ||
      normalized.contains('\u0000') ||
      normalized.startsWith('/') ||
      RegExp(r'^[a-zA-Z]:([/\\]|$)').hasMatch(normalized)) {
    throw ArgumentError('Invalid input file name: "$rawName".');
  }
  for (final String segment in normalized.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw ArgumentError('Invalid input file name: "$rawName".');
    }
  }
}

String _asString(Object? value) {
  if (value == null) {
    return '';
  }
  if (value is String) {
    return value;
  }
  if (value is List<int>) {
    return utf8.decode(value, allowMalformed: true);
  }
  return '$value';
}

List<Object?> _asObjectList(Object? value) {
  if (value is List<Object?>) {
    return value;
  }
  if (value is List) {
    return value.cast<Object?>();
  }
  return const <Object?>[];
}

Map<String, Object?> _asMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map(
      (Object? key, Object? item) =>
          MapEntry<String, Object?>(key.toString(), item),
    );
  }
  return <String, Object?>{};
}
