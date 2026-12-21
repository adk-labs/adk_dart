import 'package:adk/src/cli/cli_eval.dart';
import 'package:adk_dart/src/types/content.dart';
import 'package:test/test.dart';

void main() {
  test('convertContentToText omits thought parts and preserves answer text', () {
    final Content content = Content.modelText('internal reasoning').copyWith(
      parts: <Part>[
        Part(text: 'thinking...', thought: true),
        Part.text('first answer'),
        Part(text: 'more thought', thought: true),
        Part.text('second answer'),
      ],
    );
    expect(convertContentToText(content), 'first answer\nsecond answer');
    expect(
      convertContentToText(
        Content(role: 'model', parts: <Part>[Part(text: 'only', thought: true)]),
      ),
      '',
    );
    expect(convertContentToText(null), '');
  });
}
