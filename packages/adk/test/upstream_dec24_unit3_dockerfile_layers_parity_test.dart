import 'dart:io';

import 'package:adk/src/cli/deployers/_dockerfile_template.dart';
import 'package:test/test.dart';

void main() {
  group('Dockerfile agent deps layer caching (adk-python cf1c01c6f)', () {
    test('detects normal index requirements vs local path/archive dependencies', () {
      expect(
        hasLocalPathDependency('requests>=2.31\ngoogle-genai[all]==1.0.0 # comment\n'),
        isFalse,
      );
      expect(
        hasLocalPathDependency(
          'requests == 2.31.0\nhttpx >= 0.27, < 1.0\npkg[extra] == 1.0 ; python_version >= "3.10"\n',
        ),
        isFalse,
      );
      expect(hasLocalPathDependency('foo bar\n'), isTrue);
      expect(hasLocalPathDependency('./local_pkg\n'), isTrue);
      expect(hasLocalPathDependency('-e ./editable\n'), isTrue);
      expect(hasLocalPathDependency('mypkg @ file:///tmp/mypkg.whl\n'), isTrue);
      expect(hasLocalPathDependency('pkg.tar.gz\n'), isTrue);
      expect(hasLocalPathDependency('requests \\\n  ==2.31\n'), isTrue);
    });

    test('installs requirements.txt before copying agent source when no local deps', () {
      final String dockerfile = renderDockerfile(
        appName: 'demo_agent',
        port: 8080,
        cmdArgs: const <String>['adk', 'api_server', '/app/agents'],
        hasRequirementsTxt: true,
        hasLocalDeps: false,
      );

      final int copyReqIdx = dockerfile.indexOf(
        'COPY --chown=myuser:myuser "agents/demo_agent/requirements.txt" "/app/agents/demo_agent/requirements.txt"',
      );
      final int pipInstallIdx = dockerfile.indexOf(
        'RUN ["pip","install","-r","/app/agents/demo_agent/requirements.txt"]',
      );
      final int copySourceIdx = dockerfile.indexOf(
        'COPY --chown=myuser:myuser "agents/demo_agent/" "/app/agents/demo_agent/"',
      );
      expect(copyReqIdx, greaterThanOrEqualTo(0));
      expect(pipInstallIdx, greaterThan(copyReqIdx));
      expect(copySourceIdx, greaterThan(pipInstallIdx));
    });

    test('preserves copy-before-install order when local deps exist', () {
      final String dockerfile = renderDockerfile(
        appName: 'demo_agent',
        port: 8080,
        cmdArgs: const <String>['adk', 'api_server', '/app/agents'],
        hasRequirementsTxt: true,
        hasLocalDeps: true,
      );

      final int copySourceIdx = dockerfile.indexOf(
        'COPY --chown=myuser:myuser "agents/demo_agent/" "/app/agents/demo_agent/"',
      );
      final int pipInstallIdx = dockerfile.indexOf(
        'RUN ["pip","install","-r","/app/agents/demo_agent/requirements.txt"]',
      );
      expect(copySourceIdx, greaterThanOrEqualTo(0));
      expect(pipInstallIdx, greaterThan(copySourceIdx));
    });

    test('inspectRequirements handles missing, standard, and local files', () {
      final Directory tmp = Directory.systemTemp.createTempSync('adk_req_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      expect(
        inspectRequirements('${tmp.path}/missing.txt'),
        (hasRequirements: false, hasLocalDeps: false),
      );

      final File normalFile = File('${tmp.path}/normal.txt')
        ..writeAsStringSync('requests>=2.0\n');
      expect(
        inspectRequirements(normalFile.path),
        (hasRequirements: true, hasLocalDeps: false),
      );

      final File localFile = File('${tmp.path}/local.txt')
        ..writeAsStringSync('./vendor/pkg.whl\n');
      expect(
        inspectRequirements(localFile.path),
        (hasRequirements: true, hasLocalDeps: true),
      );
    });
  });
}
