/// LLM flow pipeline components and processors.
library;

import 'dart:convert';
import 'dart:developer' as developer;

import '../../agents/invocation_context.dart';
import '../../agents/llm_agent.dart';
import '../../code_executors/base_code_executor.dart';
import '../../code_executors/code_execution_utils.dart';
import '../../code_executors/code_executor_context.dart';
import '../../events/event.dart';
import '../../events/event_actions.dart';
import '../../models/llm_request.dart';
import '../../models/llm_response.dart';
import '../../planners/base_planner.dart';
import '../../planners/built_in_planner.dart';
import '../../sessions/session_util.dart';
import '../../types/content.dart';
import 'base_llm_flow.dart';

final RegExp _fencedCodePattern = RegExp(
  r'```(?:[a-zA-Z0-9_+\-]+)?\s*\n([\s\S]*?)```',
);

const String _nonBuiltinExecutorInstruction = '''
# CRITICAL: Code execution format

You have access to an external Python sandbox managed by the host
application. To run Python code, output it inside a fenced markdown
block exactly like this:

{code_fence_start}print("hello")
{code_fence_end}

DO NOT emit native executable_code parts.
DO NOT attempt to call a code_execution tool — no such tool is
registered for this request and the API will reject the response with
UNEXPECTED_TOOL_CALL or MALFORMED_FUNCTION_CALL.

Always wrap Python code in the markdown fence shown above.
''';

const String _dataFileHelperLib = '''
import pandas as pd

def crop(s: str, max_chars: int = 64) -> str:
  """Crops a string to max_chars characters."""
  if len(s) <= max_chars:
    return s
  if max_chars >= 3:
    return s[:max_chars - 3] + '...'
  return s[:max_chars]

def explore_df(df: pd.DataFrame) -> None:
  """Prints some information about a pandas DataFrame."""

  with pd.option_context(
      'display.max_columns', None, 'display.expand_frame_repr', False
  ):
    df_dtypes = df.dtypes
    df_nulls = (len(df) - df.isnull().sum()).apply(
        lambda x: f'{x} / {df.shape[0]} non-null'
    )
    df_unique_count = df.apply(lambda x: len(x.unique()))
    df_unique = df.apply(lambda x: crop(str(list(x.unique()))))
    df_info = pd.concat(
        (
            df_dtypes.rename('Dtype'),
            df_nulls.rename('Non-Null Count'),
            df_unique_count.rename('Unique Values Count'),
            df_unique.rename('Unique Values'),
        ),
        axis=1,
    )
    df_info.index.name = 'Columns'
    print(f"""Total rows: {df.shape[0]}
Total columns: {df.shape[1]}

{df_info}""")
''';

class _DataFileUtil {
  const _DataFileUtil({
    required this.extension,
    required this.loaderCodeTemplate,
  });

  final String extension;
  final String loaderCodeTemplate;
}

const Map<String, _DataFileUtil> _dataFileUtilMap = <String, _DataFileUtil>{
  'text/csv': _DataFileUtil(
    extension: '.csv',
    loaderCodeTemplate: 'pd.read_csv({filename})',
  ),
};

bool _supportsProcessLlmRequest(BaseCodeExecutor executor) {
  try {
    final Object? method = (executor as dynamic).processLlmRequest;
    return method is Function;
  } on NoSuchMethodError {
    return false;
  }
}

/// Normalizes code execution results and data files before request submission.
class CodeExecutionRequestProcessor extends BaseLlmRequestProcessor {
  @override
  String get name => 'code_execution';

  /// Rewrites prior code execution result payloads and optimizes inline data files.
  @override
  Stream<Event> runAsync(
    InvocationContext invocationContext,
    LlmRequest llmRequest,
  ) async* {
    final BaseCodeExecutor? codeExecutor = _getCodeExecutor(invocationContext);
    if (codeExecutor == null) {
      return;
    }

    await for (final Event event in _runPreProcessor(
      invocationContext,
      llmRequest,
      codeExecutor,
    )) {
      yield event;
    }

    final (String, String) codeBlockDelimiter =
        codeExecutor.codeBlockDelimiters.isNotEmpty
        ? codeExecutor.codeBlockDelimiters.first
        : ('', '');

    for (final Content content in llmRequest.contents) {
      if (_shouldUseLegacyResultFormatting(content)) {
        for (final Part part in content.parts) {
          final Object? result = part.codeExecutionResult;
          if (result == null) {
            continue;
          }
          final String resultText = _formatExecutionResult(result);
          if (part.text == null || part.text!.trim().isEmpty) {
            part.text = resultText;
          } else {
            part.text = '${part.text}\n\n$resultText';
          }
          part.codeExecutionResult = null;
        }
      } else {
        CodeExecutionUtils.convertCodeExecutionParts(
          content,
          codeBlockDelimiter,
          codeExecutor.executionResultDelimiters,
        );
      }
    }
  }
}

bool _shouldUseLegacyResultFormatting(Content content) {
  if (content.parts.isEmpty) {
    return false;
  }
  if (content.parts.length == 1 &&
      content.parts.first.codeExecutionResult is Map) {
    final Map<Object?, Object?> result =
        content.parts.first.codeExecutionResult! as Map<Object?, Object?>;
    return !result.containsKey('output');
  }
  return content.parts.any(
    (Part p) =>
        p.codeExecutionResult is Map &&
        !(p.codeExecutionResult! as Map).containsKey('output'),
  );
}

Stream<Event> _runPreProcessor(
  InvocationContext invocationContext,
  LlmRequest llmRequest,
  BaseCodeExecutor codeExecutor,
) async* {
  if (_supportsProcessLlmRequest(codeExecutor)) {
    (codeExecutor as dynamic).processLlmRequest(llmRequest);
    return;
  }

  if (!codeExecutor.optimizeDataFile) {
    return;
  }

  final (String, String) codeBlockDelimiter =
      codeExecutor.codeBlockDelimiters.isNotEmpty
      ? codeExecutor.codeBlockDelimiters.first
      : ('```tool_code\n', '\n```');

  llmRequest.appendInstructions(<String>[
    _nonBuiltinExecutorInstruction
        .replaceAll('{code_fence_start}', codeBlockDelimiter.$1)
        .replaceAll('{code_fence_end}', codeBlockDelimiter.$2),
  ]);

  final CodeExecutorContext codeExecutorContext = CodeExecutorContext(
    invocationContext.session.state,
  );

  if (codeExecutorContext.getErrorCount(invocationContext.invocationId) >=
      codeExecutor.errorRetryAttempts) {
    return;
  }

  final List<CodeExecutionFile> allInputFiles = _extractAndReplaceInlineFiles(
    codeExecutorContext,
    llmRequest,
  );
  final Set<String> processedFileNames = codeExecutorContext
      .getProcessedFileNames()
      .toSet();
  final List<CodeExecutionFile> filesToProcess = allInputFiles
      .where(
        (CodeExecutionFile f) => !processedFileNames.contains(f.name),
      )
      .toList(growable: false);

  for (final CodeExecutionFile file in filesToProcess) {
    final String? codeStr = _getDataFilePreprocessingCode(file);
    if (codeStr == null) {
      return;
    }

    final Content codeContent = Content(
      role: 'model',
      parts: <Part>[
        Part.text('Processing input file: `${file.name}`'),
        CodeExecutionUtils.buildExecutableCodePart(codeStr),
      ],
    );
    llmRequest.contents.add(codeContent.copyWith());
    yield Event(
      invocationId: invocationContext.invocationId,
      author: invocationContext.agent.name,
      branch: invocationContext.branch,
      content: codeContent,
    );

    final CodeExecutionResult codeExecutionResult = await codeExecutor
        .executeCode(
          invocationContext,
          CodeExecutionInput(
            code: codeStr,
            inputFiles: <CodeExecutionFile>[file],
            executionId: _getOrSetExecutionId(
              invocationContext,
              codeExecutorContext,
              codeExecutor,
            ),
          ),
        );
    codeExecutorContext.updateCodeExecutionResult(
      invocationContext.invocationId,
      codeStr,
      codeExecutionResult.stdout,
      codeExecutionResult.stderr,
    );
    codeExecutorContext.addProcessedFileNames(<String>[file.name]);

    final Event executionResultEvent = await _postProcessCodeExecutionResult(
      invocationContext,
      codeExecutorContext,
      codeExecutionResult,
    );
    yield executionResultEvent;
    final Content? executionResultContent = executionResultEvent.content;
    if (executionResultContent == null) {
      throw StateError('Code-execution result event must contain content.');
    }
    llmRequest.contents.add(executionResultContent.copyWith());
  }
}

/// Executes fenced code blocks returned by the model.
class CodeExecutionResponseProcessor extends BaseLlmResponseProcessor {
  @override
  String get name => 'code_execution';

  /// Emits execution events and suppresses the original code-only model output.
  @override
  Stream<Event> runAsync(
    InvocationContext invocationContext,
    LlmResponse llmResponse,
  ) async* {
    if (llmResponse.partial == true) {
      return;
    }

    final BaseCodeExecutor? codeExecutor = _getCodeExecutor(invocationContext);
    if (codeExecutor == null) {
      return;
    }

    final Content? content = llmResponse.content;
    if (content == null || content.parts.isEmpty) {
      return;
    }

    if (_supportsProcessLlmRequest(codeExecutor)) {
      yield* _saveImageArtifactsAndYield(invocationContext, content);
      return;
    }

    final CodeExecutorContext codeExecutorContext = CodeExecutorContext(
      invocationContext.session.state,
    );
    if (codeExecutorContext.getErrorCount(invocationContext.invocationId) >=
        codeExecutor.errorRetryAttempts) {
      return;
    }

    final (Content splittedContent, List<Part> thoughtParts) =
        CodeExecutionUtils.splitThoughts(
          content,
          signedOnly: _hasResponseRewritingPlanner(invocationContext),
        );
    Content responseContent = splittedContent;

    String? code = CodeExecutionUtils.extractCodeAndTruncateContent(
      responseContent,
      codeExecutor.codeBlockDelimiters,
    );
    if (code == null &&
        !responseContent.parts.any(
          (Part part) => part.codeExecutionResult != null,
        )) {
      code = _extractFirstCodeBlock(responseContent);
      if (code != null) {
        responseContent = Content(
          role: 'model',
          parts: <Part>[Part.text('Executing code:\n```sh\n$code\n```')],
        );
      }
    }

    if (code == null) {
      yield* _saveImageArtifactsAndYield(invocationContext, content);
      return;
    }

    if (thoughtParts.isNotEmpty) {
      responseContent.parts = <Part>[...thoughtParts, ...responseContent.parts];
    }

    yield Event(
      invocationId: invocationContext.invocationId,
      author: invocationContext.agent.name,
      branch: invocationContext.branch,
      content: responseContent,
      actions: EventActions(),
    );

    CodeExecutionResult result;
    try {
      result = await codeExecutor.executeCode(
        invocationContext,
        CodeExecutionInput(
          code: code,
          inputFiles: codeExecutorContext.getInputFiles(),
          executionId: _getOrSetExecutionId(
            invocationContext,
            codeExecutorContext,
            codeExecutor,
          ),
        ),
      );
    } catch (error) {
      result = CodeExecutionResult(exitCode: -1, stderr: '$error');
    }

    codeExecutorContext.updateCodeExecutionResult(
      invocationContext.invocationId,
      code,
      result.stdout,
      result.stderr,
    );

    yield await _postProcessCodeExecutionResult(
      invocationContext,
      codeExecutorContext,
      result,
    );

    // Skip the original model response and continue the code-generation loop.
    llmResponse.content = null;
  }
}

Stream<Event> _saveImageArtifactsAndYield(
  InvocationContext invocationContext,
  Content content,
) async* {
  final EventActions eventActions = EventActions();
  for (final Part part in content.parts) {
    final InlineData? inlineData = part.inlineData;
    if (inlineData != null && inlineData.mimeType.startsWith('image/')) {
      if (invocationContext.artifactService == null) {
        throw StateError('Artifact service is not initialized.');
      }
      final String rawFileName =
          (inlineData.displayName != null &&
              inlineData.displayName!.isNotEmpty)
          ? inlineData.displayName!
          : _defaultImageArtifactFileName(inlineData.mimeType);
      // Two images of one response can share a name; saving both under it
      // would make the second a new version of the first.
      final String fileName = _uniqueFileName(
        rawFileName,
        eventActions.artifactDelta.keys.toSet(),
      );
      final int version = await invocationContext.saveArtifact(
        filename: fileName,
        artifact: Part.fromInlineData(
          mimeType: inlineData.mimeType,
          data: inlineData.data,
        ),
      );
      eventActions.artifactDelta[fileName] = version;
      part.inlineData = null;
      part.text = 'Saved as artifact: $fileName. ';
    }
  }
  if (eventActions.artifactDelta.isNotEmpty) {
    yield Event(
      invocationId: invocationContext.invocationId,
      author: invocationContext.agent.name,
      branch: invocationContext.branch,
      actions: eventActions,
    );
  }
}

bool _hasResponseRewritingPlanner(InvocationContext invocationContext) {
  final Object agent = invocationContext.agent;
  if (agent is! LlmAgent) {
    return false;
  }
  final Object? planner = agent.planner;
  if (planner is BasePlanner) {
    return planner is! BuiltInPlanner;
  }
  return planner != null && planner != false && '$planner'.isNotEmpty;
}

List<CodeExecutionFile> _extractAndReplaceInlineFiles(
  CodeExecutorContext codeExecutorContext,
  LlmRequest llmRequest,
) {
  final List<CodeExecutionFile> allInputFiles =
      codeExecutorContext.getInputFiles();
  final Set<String> savedFileNames = allInputFiles
      .map((CodeExecutionFile f) => f.name)
      .toSet();

  for (int i = 0; i < llmRequest.contents.length; i += 1) {
    final Content content = llmRequest.contents[i];
    if (content.role != 'user' || content.parts.isEmpty) {
      continue;
    }
    final List<Part> parts = content.parts;
    for (int j = 0; j < parts.length; j += 1) {
      final InlineData? inlineData = parts[j].inlineData;
      if (inlineData == null ||
          !_dataFileUtilMap.containsKey(inlineData.mimeType)) {
        continue;
      }
      final List<int> data = inlineData.data;
      if (data.isEmpty) {
        developer.log(
          'Skipping inline data file without byte content.',
          name: 'adk_dart.flows',
        );
        continue;
      }
      final String mimeType = inlineData.mimeType;
      final String fileName =
          'data_${i + 1}_${j + 1}${_dataFileUtilMap[mimeType]!.extension}';
      parts[j] = Part.text('\nAvailable file: `$fileName`\n');

      final CodeExecutionFile file = CodeExecutionFile(
        name: fileName,
        content: utf8.decode(CodeExecutionUtils.getEncodedFileContent(data)),
        mimeType: mimeType,
      );
      if (!savedFileNames.contains(fileName)) {
        codeExecutorContext.addInputFiles(<CodeExecutionFile>[file]);
        allInputFiles.add(file);
        savedFileNames.add(fileName);
      }
    }
  }
  return allInputFiles;
}

String? _getOrSetExecutionId(
  InvocationContext invocationContext,
  CodeExecutorContext codeExecutorContext,
  BaseCodeExecutor codeExecutor,
) {
  if (!codeExecutor.stateful) {
    return null;
  }
  final String executionId = deriveScopedSessionId(
    invocationContext.session.appName,
    invocationContext.session.userId,
    invocationContext.session.id,
  );
  codeExecutorContext.setExecutionId(executionId);
  return executionId;
}

Future<Event> _postProcessCodeExecutionResult(
  InvocationContext invocationContext,
  CodeExecutorContext codeExecutorContext,
  CodeExecutionResult codeExecutionResult,
) async {
  final Content resultContent = Content(
    role: 'model',
    parts: <Part>[
      CodeExecutionUtils.buildCodeExecutionResultPart(codeExecutionResult),
    ],
  );
  final EventActions eventActions = EventActions(
    stateDelta: codeExecutorContext.getStateDelta(),
  );

  if (codeExecutionResult.stderr.isNotEmpty) {
    codeExecutorContext.incrementErrorCount(invocationContext.invocationId);
  } else {
    codeExecutorContext.resetErrorCount(invocationContext.invocationId);
  }

  for (final CodeExecutionFile outputFile in codeExecutionResult.outputFiles) {
    if (invocationContext.artifactService == null) {
      throw StateError('Artifact service is not initialized.');
    }
    final int version = await invocationContext.saveArtifact(
      filename: outputFile.name,
      artifact: Part.fromInlineData(
        mimeType: outputFile.mimeType,
        data: _getContentAsBytes(outputFile.content),
      ),
    );
    eventActions.artifactDelta[outputFile.name] = version;
  }

  return Event(
    invocationId: invocationContext.invocationId,
    author: invocationContext.agent.name,
    branch: invocationContext.branch,
    content: resultContent,
    actions: eventActions,
  );
}

String? _getDataFilePreprocessingCode(CodeExecutionFile file) {
  final _DataFileUtil? util = _dataFileUtilMap[file.mimeType];
  if (util == null) {
    return null;
  }
  String varName = file.name.contains('.')
      ? file.name.substring(0, file.name.lastIndexOf('.'))
      : file.name;
  varName = varName.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
  if (varName.isEmpty) {
    varName = '_data';
  } else if (RegExp(r'^\d').hasMatch(varName)) {
    varName = '_$varName';
  }
  final String loaderCode = util.loaderCodeTemplate.replaceAll(
    '{filename}',
    jsonEncode(file.name),
  );
  return '''
$_dataFileHelperLib

# Load the dataframe.
$varName = $loaderCode

# Use `explore_df` to guide my analysis.
explore_df($varName)
''';
}

/// Returns the configured agent code executor, if any.
BaseCodeExecutor? _getCodeExecutor(InvocationContext invocationContext) {
  final Object agent = invocationContext.agent;
  if (agent is! LlmAgent) {
    return null;
  }
  final Object? codeExecutor = agent.codeExecutor;
  if (codeExecutor is BaseCodeExecutor) {
    return codeExecutor;
  }
  return null;
}

/// Extracts the first fenced code block from [content].
String? _extractFirstCodeBlock(Content content) {
  for (final Part part in content.parts) {
    if (part.thought) {
      continue;
    }
    final String? text = part.text;
    if (text == null || text.isEmpty) {
      continue;
    }
    final RegExpMatch? match = _fencedCodePattern.firstMatch(text);
    if (match == null) {
      continue;
    }
    final String? code = match.group(1)?.trim();
    if (code != null && code.isNotEmpty) {
      return code;
    }
  }
  return null;
}

/// Formats execution [result] into a readable text block.
String _formatExecutionResult(Object result) {
  if (result is Map) {
    final Object? exitCode = result['exitCode'] ?? result['exit_code'];
    final Object? stdout = result['stdout'];
    final Object? stderr = result['stderr'];
    final Object? timedOut = result['timedOut'] ?? result['timed_out'];
    return <String>[
      'Code execution result:',
      if (exitCode != null) 'exitCode: $exitCode',
      if (timedOut != null) 'timedOut: $timedOut',
      if (stdout != null && '$stdout'.isNotEmpty) 'stdout:\n$stdout',
      if (stderr != null && '$stderr'.isNotEmpty) 'stderr:\n$stderr',
    ].join('\n');
  }
  return 'Code execution result:\n$result';
}

List<int> _getContentAsBytes(Object content) {
  if (content is List<int>) {
    return content;
  }
  if (content is String) {
    try {
      return base64Decode(content);
    } catch (_) {
      return utf8.encode(content);
    }
  }
  return utf8.encode('$content');
}

String _uniqueFileName(String fileName, Set<String> taken) {
  if (!taken.contains(fileName)) {
    return fileName;
  }
  final int lastSlash = fileName.lastIndexOf('/');
  final int lastDot = fileName.lastIndexOf('.');
  final String stem;
  final String extension;
  if (lastDot <= lastSlash + 1) {
    stem = fileName;
    extension = '';
  } else {
    stem = fileName.substring(0, lastDot);
    extension = fileName.substring(lastDot);
  }
  int number = 1;
  while (taken.contains('${stem}_$number$extension')) {
    number += 1;
  }
  return '${stem}_$number$extension';
}

String _defaultImageArtifactFileName(String mimeType) {
  final DateTime now = DateTime.now();
  String twoDigits(int n) => n.toString().padLeft(2, '0');
  final String timestamp =
      '${now.year}${twoDigits(now.month)}${twoDigits(now.day)}_'
      '${twoDigits(now.hour)}${twoDigits(now.minute)}${twoDigits(now.second)}';
  final String ext = mimeType.contains('/') ? mimeType.split('/').last : 'png';
  return '$timestamp.$ext';
}
