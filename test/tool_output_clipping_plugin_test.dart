import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _DummyTool extends BaseTool {
  _DummyTool(String name) : super(name: name, description: 'dummy');

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    return const <String, Object?>{'ok': true};
  }
}

Future<ToolContext> _makeToolContext({
  BaseArtifactService? artifactService,
  String? functionCallId,
}) async {
  final InMemorySessionService sessionService = InMemorySessionService();
  final Session session = await sessionService.createSession(
    appName: 'app',
    userId: 'u1',
    sessionId: 's1',
  );
  final InvocationContext invCtx = InvocationContext(
    invocationId: 'inv-1',
    agent: Agent(name: 'root', instruction: 'test'),
    session: session,
    sessionService: sessionService,
    artifactService: artifactService,
  );
  return ToolContext(invCtx, functionCallId: functionCallId);
}

void main() {
  group('ToolOutputClippingPlugin constructor validation', () {
    test('rejects invalid maxChars, maxArtifactBytes, and headRatio', () {
      expect(() => ToolOutputClippingPlugin(maxChars: 0), throwsArgumentError);
      expect(() => ToolOutputClippingPlugin(maxChars: -5), throwsArgumentError);
      expect(
        () => ToolOutputClippingPlugin(maxArtifactBytes: 0),
        throwsArgumentError,
      );
      expect(
        () => ToolOutputClippingPlugin(maxArtifactBytes: -1),
        throwsArgumentError,
      );
      expect(() => ToolOutputClippingPlugin(headRatio: 0.0), throwsArgumentError);
      expect(() => ToolOutputClippingPlugin(headRatio: 1.0), throwsArgumentError);
      expect(
        () => ToolOutputClippingPlugin(headRatio: double.nan),
        throwsArgumentError,
      );
    });
  });

  group('ToolOutputClippingPlugin passthrough guards', () {
    test('returns null when within budget, excluded, not allowed, or bare media', () async {
      final ToolContext ctx = await _makeToolContext();
      final ToolOutputClippingPlugin plugin = ToolOutputClippingPlugin(
        maxChars: 120,
        excludedToolNames: const <String>['skip_me'],
      );
      final Map<String, dynamic> huge = <String, dynamic>{
        'text': 'x' * 500,
      };

      expect(
        await plugin.afterToolCallback(
          tool: _DummyTool('ok'),
          toolArgs: const <String, dynamic>{},
          toolContext: ctx,
          result: <String, dynamic>{'text': 'short'},
        ),
        isNull,
      );
      expect(
        await plugin.afterToolCallback(
          tool: _DummyTool('skip_me'),
          toolArgs: const <String, dynamic>{},
          toolContext: ctx,
          result: huge,
        ),
        isNull,
      );
      expect(
        await plugin.afterToolCallback(
          tool: _DummyTool('media'),
          toolArgs: const <String, dynamic>{},
          toolContext: ctx,
          result: <String, dynamic>{
            'result': Part.fromInlineData(
              mimeType: 'image/png',
              data: List<int>.filled(500, 1),
            ),
          },
        ),
        isNull,
      );

      final ToolOutputClippingPlugin allowlisted = ToolOutputClippingPlugin(
        maxChars: 100,
        toolNames: const <String>['allowed'],
      );
      expect(
        await allowlisted.afterToolCallback(
          tool: _DummyTool('other'),
          toolArgs: const <String, dynamic>{},
          toolContext: ctx,
          result: huge,
        ),
        isNull,
      );
    });

    test('skips ComputerUseTool by default unless explicitly allowlisted', () async {
      final ToolContext ctx = await _makeToolContext();
      final ComputerUseTool computerTool = ComputerUseTool(
        name: 'computer',
        func: (Map<String, dynamic> args, ToolContext context) async =>
            <String, Object?>{'screenshot': 'a' * 500},
        screenSize: const (1000, 1000),
      );
      final Map<String, dynamic> result = <String, dynamic>{
        'screenshot': 'a' * 500,
      };

      final ToolOutputClippingPlugin defaultPlugin = ToolOutputClippingPlugin(
        maxChars: 120,
      );
      expect(
        await defaultPlugin.afterToolCallback(
          tool: computerTool,
          toolArgs: const <String, dynamic>{},
          toolContext: ctx,
          result: result,
        ),
        isNull,
      );

      final ToolOutputClippingPlugin explicitPlugin = ToolOutputClippingPlugin(
        maxChars: 120,
        toolNames: const <String>['computer'],
      );
      final Map<String, dynamic>? clipped = await explicitPlugin.afterToolCallback(
        tool: computerTool,
        toolArgs: const <String, dynamic>{},
        toolContext: ctx,
        result: result,
      );
      expect(clipped, isNotNull);
      expect(jsonEncode(clipped).length, lessThanOrEqualTo(120));
    });
  });

  group('ToolOutputClippingPlugin strategies and bounds', () {
    test('clips strings with head, tail, and headTail while preserving metadata', () async {
      final ToolContext ctx = await _makeToolContext();
      final String body = 'HEAD_${'m' * 400}_TAIL';
      final Map<String, dynamic> input = <String, dynamic>{
        'status': 'ok',
        'error': 'none',
        'data': body,
      };

      final Map<String, dynamic>? head = await ToolOutputClippingPlugin(
        maxChars: 180,
        strategy: ToolOutputClippingStrategy.head,
      ).afterToolCallback(
        tool: _DummyTool('t'),
        toolArgs: const <String, dynamic>{},
        toolContext: ctx,
        result: input,
      );
      expect(head!['status'], 'ok');
      expect(head['error'], 'none');
      expect(head['data'], startsWith('HEAD_'));
      expect(head['data'], contains('... [clipped '));
      expect(jsonEncode(head).length, lessThanOrEqualTo(180));

      final Map<String, dynamic>? tail = await ToolOutputClippingPlugin(
        maxChars: 180,
        strategy: ToolOutputClippingStrategy.tail,
      ).afterToolCallback(
        tool: _DummyTool('t'),
        toolArgs: const <String, dynamic>{},
        toolContext: ctx,
        result: input,
      );
      expect(tail!['data'], endsWith('_TAIL'));
      expect(tail['data'], contains('... [clipped '));
      expect(jsonEncode(tail).length, lessThanOrEqualTo(180));

      final Map<String, dynamic>? headTail = await ToolOutputClippingPlugin(
        maxChars: 180,
        strategy: ToolOutputClippingStrategy.headTail,
        headRatio: 0.4,
      ).afterToolCallback(
        tool: _DummyTool('t'),
        toolArgs: const <String, dynamic>{},
        toolContext: ctx,
        result: input,
      );
      expect(headTail!['data'], startsWith('HEAD_'));
      expect(headTail['data'], endsWith('_TAIL'));
      expect(headTail['data'], contains('... [clipped '));
      expect(jsonEncode(headTail).length, lessThanOrEqualTo(180));
    });

    test('clips text Parts and lists within budget', () async {
      final ToolContext ctx = await _makeToolContext();
      final Map<String, dynamic>? partResult = await ToolOutputClippingPlugin(
        maxChars: 160,
      ).afterToolCallback(
        tool: _DummyTool('t'),
        toolArgs: const <String, dynamic>{},
        toolContext: ctx,
        result: <String, dynamic>{'result': Part.text('z' * 500)},
      );
      expect(partResult!['result'], isA<Part>());
      final String clippedPartText = (partResult['result'] as Part).text!;
      expect(clippedPartText, contains('... [clipped '));
      expect(
        jsonEncode(<String, Object?>{'result': clippedPartText}).length,
        lessThanOrEqualTo(160),
      );

      final Map<String, dynamic>? listResult = await ToolOutputClippingPlugin(
        maxChars: 180,
        strategy: ToolOutputClippingStrategy.headTail,
      ).afterToolCallback(
        tool: _DummyTool('t'),
        toolArgs: const <String, dynamic>{},
        toolContext: ctx,
        result: <String, dynamic>{
          'items': List<String>.generate(40, (int i) => 'item-$i'),
        },
      );
      final List<Object?> items = listResult!['items'] as List<Object?>;
      expect(items.first, 'item-0');
      expect(items.last, 'item-39');
      expect(items.any((Object? e) => '$e'.contains('... [clipped ')), isTrue);
      expect(jsonEncode(listResult).length, lessThanOrEqualTo(180));
    });

    test('respects JSON escaping bounds and preserves UTF-16 surrogate pairs', () async {
      final ToolContext ctx = await _makeToolContext();
      final String escaped = '"\n\\😀' * 120;
      final Map<String, dynamic>? clipped = await ToolOutputClippingPlugin(
        maxChars: 180,
      ).afterToolCallback(
        tool: _DummyTool('esc'),
        toolArgs: const <String, dynamic>{},
        toolContext: ctx,
        result: <String, dynamic>{'text': escaped},
      );
      expect(clipped, isNotNull);
      final String text = clipped!['text'] as String;
      expect(jsonEncode(clipped).length, lessThanOrEqualTo(180));
      // Verify no lone surrogates were created.
      for (int i = 0; i < text.length; i++) {
        final int unit = text.codeUnitAt(i);
        if (unit >= 0xD800 && unit <= 0xDBFF) {
          expect(i + 1 < text.length, isTrue);
          final int next = text.codeUnitAt(i + 1);
          expect(next >= 0xDC00 && next <= 0xDFFF, isTrue);
          i++;
        } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
          fail('Found lone low surrogate at index $i');
        }
      }
    });

    test('falls back to bounded preview for pathological many-key dicts and preserves media', () async {
      final ToolContext ctx = await _makeToolContext();
      final Part img = Part.fromInlineData(
        mimeType: 'image/png',
        data: const <int>[1, 2, 3, 4],
      );
      final Map<String, dynamic> manyKeys = <String, dynamic>{
        'status': 'ok',
        'img': img,
        for (int i = 0; i < 80; i++) 'k$i': 'v$i',
      };
      final Map<String, dynamic>? clipped = await ToolOutputClippingPlugin(
        maxChars: 200,
      ).afterToolCallback(
        tool: _DummyTool('many'),
        toolArgs: const <String, dynamic>{},
        toolContext: ctx,
        result: manyKeys,
      );
      expect(clipped, isNotNull);
      expect(clipped!['clipped'], isTrue);
      expect(clipped['status'], 'ok');
      expect(clipped['original_chars'], isA<int>());
      expect(clipped['output'], isA<String>());
      expect(clipped['_preserved_media'], <Part>[img]);
    });
  });

  group('ToolOutputClippingPlugin media hoisting and artifact offload', () {
    test('hoists depth-1 media from wrapped single-key result list', () async {
      final ToolContext ctx = await _makeToolContext();
      final Part img1 = Part.fromInlineData(
        mimeType: 'image/png',
        data: const <int>[9, 8, 7],
      );
      final Part img2 = Part.fromFileData(
        fileUri: 'gs://bucket/a.png',
        mimeType: 'image/png',
      );
      final Map<String, dynamic>? clipped = await ToolOutputClippingPlugin(
        maxChars: 160,
      ).afterToolCallback(
        tool: _DummyTool('list_media'),
        toolArgs: const <String, dynamic>{},
        toolContext: ctx,
        result: <String, dynamic>{
          'result': <Object?>[
            img1,
            <String, Object?>{'label': 'x' * 300, 'thumb': img2},
          ],
        },
      );
      expect(clipped, isNotNull);
      expect(clipped!['_preserved_media'], <Part>[img1, img2]);
    });

    test('saves full JSON with media metadata, attaches hint, auto-excludes load_artifacts, and enforces maxArtifactBytes', () async {
      final InMemoryArtifactService artifactService =
          InMemoryArtifactService();
      final ToolContext ctx = await _makeToolContext(
        artifactService: artifactService,
        functionCallId: 'call/123',
      );
      final ToolOutputClippingPlugin plugin = ToolOutputClippingPlugin(
        maxChars: 240,
        saveToArtifact: true,
      );

      // load_artifacts is automatically excluded when saveToArtifact=true.
      expect(
        await plugin.afterToolCallback(
          tool: _DummyTool('load_artifacts'),
          toolArgs: const <String, dynamic>{},
          toolContext: ctx,
          result: <String, dynamic>{'text': 'a' * 500},
        ),
        isNull,
      );

      final Map<String, dynamic>? clipped = await plugin.afterToolCallback(
        tool: _DummyTool('fetch_data'),
        toolArgs: const <String, dynamic>{},
        toolContext: ctx,
        result: <String, dynamic>{
          'text': 'a' * 500,
          'img': Part.fromInlineData(
            mimeType: 'image/png',
            data: const <int>[1, 2, 3],
          ),
          'file': Part.fromFileData(
            fileUri: 'gs://b/f.pdf',
            mimeType: 'application/pdf',
          ),
        },
      );
      expect(clipped, isNotNull);
      final String? filename = clipped!['_clipped_artifact'] as String?;
      expect(filename, 'clipped_fetch_data_call_123.json');
      expect(clipped['_clipped_hint'], contains(filename!));
      expect(clipped['img'], isA<Part>());
      expect(clipped['file'], isA<Part>());
      final Map<String, Object?> clippedWithoutMedia = Map<String, Object?>.of(
        clipped,
      )..remove('img')..remove('file');
      expect(jsonEncode(clippedWithoutMedia).length, lessThanOrEqualTo(240));

      final Part? saved = await artifactService.loadArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: filename,
      );
      expect(saved, isNotNull);
      final Map<String, Object?> decoded =
          jsonDecode(utf8.decode(saved!.inlineData!.data))
              as Map<String, Object?>;
      expect(decoded['text'], 'a' * 500);
      expect(decoded['img'], <String, Object?>{
        '_part_type': 'inline_data',
        'mime_type': 'image/png',
        'size_bytes': 3,
      });
      expect(decoded['file'], <String, Object?>{
        '_part_type': 'file_data',
        'file_uri': 'gs://b/f.pdf',
        'mime_type': 'application/pdf',
      });

      // Exceeds maxArtifactBytes: still clips without saving artifact.
      final Map<String, dynamic>? tooBig = await ToolOutputClippingPlugin(
        maxChars: 120,
        saveToArtifact: true,
        maxArtifactBytes: 200,
      ).afterToolCallback(
        tool: _DummyTool('huge'),
        toolArgs: const <String, dynamic>{},
        toolContext: ctx,
        result: <String, dynamic>{'text': 'b' * 500},
      );
      expect(tooBig, isNotNull);
      expect(tooBig!.containsKey('_clipped_artifact'), isFalse);

      // No artifactService: catches StateError and degrades gracefully.
      final ToolContext noArtifactCtx = await _makeToolContext();
      final Map<String, dynamic>? degraded = await plugin.afterToolCallback(
        tool: _DummyTool('fetch_data'),
        toolArgs: const <String, dynamic>{},
        toolContext: noArtifactCtx,
        result: <String, dynamic>{'text': 'c' * 500},
      );
      expect(degraded, isNotNull);
      expect(degraded!.containsKey('_clipped_artifact'), isFalse);
      expect(jsonEncode(degraded).length, lessThanOrEqualTo(240));
    });
  });
}
