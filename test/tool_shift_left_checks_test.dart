import 'dart:io';

import 'package:test/test.dart';

void main() {
  group('Shift-left tool checks', () {
    test('tool/check_package_sync.dart passes for all 5 packages and skill mirrors', () async {
      final ProcessResult result = await Process.run(
        Platform.resolvedExecutable,
        const <String>['run', 'tool/check_package_sync.dart'],
      );
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
      expect('${result.stdout}', contains('Package sync check passed.'));
    });

    test('tool/check_docs_and_mermaid.dart passes across docs and skills', () async {
      final ProcessResult result = await Process.run(
        Platform.resolvedExecutable,
        const <String>['run', 'tool/check_docs_and_mermaid.dart'],
      );
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
      expect('${result.stdout}', contains('Docs & Mermaid check passed.'));
    });
  });
}
