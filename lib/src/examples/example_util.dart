/// Utilities for formatting and retrieving few-shot examples.
library;

import 'dart:convert';

import '../sessions/session.dart';
import '../types/content.dart';
import 'base_example_provider.dart';
import 'example.dart';

const String _examplesIntro =
    '<EXAMPLES>\nBegin few-shot\nThe following are examples of user queries '
    'and model responses using the available tools.\n\n';
const String _examplesEnd = 'End few-shot\n<EXAMPLES>';
const String _exampleStart = 'EXAMPLE %d:\nBegin example\n';
const String _exampleEnd = 'End example\n\n';
const String _userPrefix = '[user]\n';
const String _modelPrefix = '[model]\n';
const String _functionPrefix = '```\n';
const String _functionCallPrefix = '```tool_code\n';
const String _functionCallSuffix = '\n```\n';
const String _functionResponsePrefix = '```tool_outputs\n';
const String _functionResponseSuffix = '\n```\n';

/// Converts [examples] into prompt text consumable by models.
String convertExamplesToText(List<Example> examples, String? model) {
  final StringBuffer examplesBuffer = StringBuffer();
  for (int i = 0; i < examples.length; i += 1) {
    final Example example = examples[i];
    final StringBuffer output = StringBuffer();
    output.write(_exampleStart.replaceFirst('%d', '${i + 1}'));
    output.write(_userPrefix);

    if (example.input.parts.isNotEmpty) {
      final String text = example.input.parts
          .where((Part part) => part.text != null && part.text!.isNotEmpty)
          .map((Part part) => part.text!)
          .join('\n');
      if (text.isNotEmpty) {
        output.write('$text\n');
      }
    }

    final bool gemini2 = model == null || model.contains('gemini-');
    String? previousRole;

    for (final Content content in example.output) {
      final String role = content.role == 'model' ? _modelPrefix : _userPrefix;
      if (previousRole != role) {
        output.write(role);
      }
      previousRole = role;

      for (final Part part in content.parts) {
        final FunctionCall? functionCall = part.functionCall;
        if (functionCall != null) {
          final List<String> args = <String>[];
          functionCall.args.forEach((String key, dynamic value) {
            if (value is String) {
              args.add('$key=${_formatPythonStringLiteral(value)}');
            } else {
              args.add('$key=$value');
            }
          });
          final String prefix = gemini2 ? _functionPrefix : _functionCallPrefix;
          output.write(
            '$prefix${functionCall.name}(${args.join(', ')})'
            '$_functionCallSuffix',
          );
          continue;
        }

        final FunctionResponse? functionResponse = part.functionResponse;
        if (functionResponse != null) {
          final String prefix = gemini2
              ? _functionPrefix
              : _functionResponsePrefix;
          output.write(
            '$prefix${_functionResponseJson(functionResponse)}'
            '$_functionResponseSuffix',
          );
          continue;
        }

        if (part.text != null) {
          output.write('${part.text}\n');
        }
      }
    }

    output.write(_exampleEnd);
    examplesBuffer.write(output.toString());
  }

  return '$_examplesIntro${examplesBuffer.toString()}$_examplesEnd';
}

String _functionResponseJson(FunctionResponse functionResponse) {
  final Map<String, Object?> data = <String, Object?>{
    if (functionResponse.id != null) 'id': functionResponse.id,
    'name': functionResponse.name,
    'response': functionResponse.response,
    if (functionResponse.parts != null)
      'parts': functionResponse.parts!
          .map(
            (Part p) => <String, Object?>{
              if (p.text != null) 'text': p.text,
              if (p.inlineData != null)
                'inline_data': <String, Object?>{
                  'mime_type': p.inlineData!.mimeType,
                  if (p.inlineData!.displayName != null)
                    'display_name': p.inlineData!.displayName,
                },
              if (p.fileData != null)
                'file_data': <String, Object?>{
                  'file_uri': p.fileData!.fileUri,
                  if (p.fileData!.mimeType != null)
                    'mime_type': p.fileData!.mimeType,
                },
            },
          )
          .toList(growable: false),
    if (functionResponse.scheduling != null)
      'scheduling': functionResponse.scheduling!.name,
  };
  try {
    return jsonEncode(data, toEncodable: (Object? value) => '$value');
  } catch (_) {
    return '$data';
  }
}

/// Returns latest plain user text message from [session].
String getLatestMessageFromUser(Session session) {
  if (session.events.isEmpty) {
    return '';
  }

  final event = session.events.last;
  if (event.author == 'user' && event.getFunctionResponses().isEmpty) {
    if (event.content != null &&
        event.content!.parts.isNotEmpty &&
        event.content!.parts.first.text != null) {
      return event.content!.parts.first.text!;
    }
  }

  return '';
}

/// Builds a few-shot prompt section from list/provider [examples].
String buildExampleSi(Object examples, String query, String? model) {
  if (examples is List<Example>) {
    return convertExamplesToText(examples, model);
  }
  if (examples is BaseExampleProvider) {
    return convertExamplesToText(examples.getExamples(query), model);
  }

  throw ArgumentError('Invalid example configuration');
}

String _formatPythonStringLiteral(String value) {
  final bool useDoubleQuote = value.contains("'") && !value.contains('"');
  final String quote = useDoubleQuote ? '"' : "'";
  final StringBuffer out = StringBuffer(quote);
  for (int i = 0; i < value.length; i += 1) {
    final int code = value.codeUnitAt(i);
    if (code == 0x5C) {
      out.write(r'\\');
    } else if (code == 0x0A) {
      out.write(r'\n');
    } else if (code == 0x0D) {
      out.write(r'\r');
    } else if (code == 0x09) {
      out.write(r'\t');
    } else if ((useDoubleQuote && code == 0x22) ||
        (!useDoubleQuote && code == 0x27)) {
      out.write('\\$quote');
    } else if (code < 0x20 || code == 0x7F) {
      out.write('\\x${code.toRadixString(16).padLeft(2, '0')}');
    } else {
      out.writeCharCode(code);
    }
  }
  out.write(quote);
  return out.toString();
}
