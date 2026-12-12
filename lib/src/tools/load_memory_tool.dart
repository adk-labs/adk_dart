/// Tool that retrieves persisted memories for the active user.
library;

import 'dart:convert';

import '../memory/memory_entry.dart';
import '../models/llm_request.dart';
import '../types/content.dart';
import 'base_tool.dart';
import 'tool_context.dart';

/// Tool that queries memory entries for the current user.
class LoadMemoryTool extends BaseTool {
  /// Creates a load-memory tool.
  LoadMemoryTool()
    : super(
        name: 'load_memory',
        description: 'Loads memories for the current user by query.',
      );

  /// Returns the query-only function declaration schema.
  @override
  FunctionDeclaration? getDeclaration() {
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'query': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['query'],
      },
    );
  }

  /// Loads memories matching the provided `query` argument.
  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final String query = '${args['query'] ?? ''}';
    final response = await toolContext.searchMemory(query);
    return <String, Object?>{
      'memories': response.memories
          .map((MemoryEntry memory) => _memoryToJson(memory))
          .toList(growable: false),
    };
  }

  /// Appends instructions describing when to call `load_memory`.
  @override
  Future<void> processLlmRequest({
    required ToolContext toolContext,
    required LlmRequest llmRequest,
  }) async {
    await super.processLlmRequest(
      toolContext: toolContext,
      llmRequest: llmRequest,
    );
    llmRequest.appendInstructions(<String>[
      '''
You have memory. You can use it to answer questions. If any questions need
you to look up the memory, you should call load_memory function with a query.
''',
    ]);
  }
}

Map<String, Object?> _memoryToJson(MemoryEntry memory) {
  final List<Part> visibleParts = memory.content.parts
      .where((Part part) => !part.thought)
      .toList(growable: false);
  final String text = visibleParts
      .where((Part part) => part.text != null && part.text!.trim().isNotEmpty)
      .map((Part part) => part.text!.trim())
      .join('\n');

  final Map<String, Object?> contentJson = <String, Object?>{
    if (memory.content.role != null) 'role': memory.content.role!,
    'parts': visibleParts.map(_partToJson).toList(growable: false),
  };

  return <String, Object?>{
    'id': memory.id,
    'author': memory.author,
    'timestamp': memory.timestamp,
    'content': contentJson,
    'text': text,
    'custom_metadata': Map<String, Object?>.from(memory.customMetadata),
  };
}

Map<String, Object?> _partToJson(Part part) {
  final Map<String, Object?> payload = <String, Object?>{};
  if (part.text != null) {
    payload['text'] = part.text!;
  }
  if (part.functionCall != null) {
    payload['function_call'] = <String, Object?>{
      'name': part.functionCall!.name,
      if (part.functionCall!.args.isNotEmpty)
        'args': Map<String, dynamic>.from(part.functionCall!.args),
      if (part.functionCall!.id != null) 'id': part.functionCall!.id!,
    };
  }
  if (part.functionResponse != null) {
    payload['function_response'] = <String, Object?>{
      'name': part.functionResponse!.name,
      if (part.functionResponse!.response.isNotEmpty)
        'response': Map<String, dynamic>.from(part.functionResponse!.response),
      if (part.functionResponse!.id != null) 'id': part.functionResponse!.id!,
    };
  }
  if (part.inlineData != null) {
    payload['inline_data'] = <String, Object?>{
      'mime_type': part.inlineData!.mimeType,
      'data': base64Encode(part.inlineData!.data),
      if (part.inlineData!.displayName != null)
        'display_name': part.inlineData!.displayName!,
    };
  }
  if (part.fileData != null) {
    payload['file_data'] = <String, Object?>{
      'file_uri': part.fileData!.fileUri,
      if (part.fileData!.mimeType != null)
        'mime_type': part.fileData!.mimeType!,
      if (part.fileData!.displayName != null)
        'display_name': part.fileData!.displayName!,
    };
  }
  if (part.executableCode != null) {
    payload['executable_code'] = part.executableCode;
  }
  if (part.codeExecutionResult != null) {
    payload['code_execution_result'] = part.codeExecutionResult;
  }
  return payload;
}

/// Structured response returned by [LoadMemoryTool].
class LoadMemoryResponse {
  /// Creates a [LoadMemoryResponse].
  LoadMemoryResponse({List<MemoryEntry>? memories})
    : memories = List<MemoryEntry>.unmodifiable(
        memories ?? const <MemoryEntry>[],
      );

  /// Retrieved memory entries matching the query.
  final List<MemoryEntry> memories;

  /// Converts this response to a JSON-serializable map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'memories': memories.map(_memoryToJson).toList(growable: false),
    };
  }
}

/// Loads memories matching [query] for the active user via [toolContext].
Future<LoadMemoryResponse> loadMemory({
  required String query,
  required ToolContext toolContext,
}) async {
  final searchMemoryResponse = await toolContext.searchMemory(query);
  return LoadMemoryResponse(memories: searchMemoryResponse.memories);
}

/// Default global [LoadMemoryTool] singleton instance.
final LoadMemoryTool loadMemoryTool = LoadMemoryTool();
