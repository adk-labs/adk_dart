import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _VersionedGcsFs extends InMemoryFsspecFilesystem {
  _VersionedGcsFs(this._version);

  final String? _version;
  bool? lastFinalizeOnClose;

  @override
  String? get gcsfsVersion => _version;

  @override
  void pipeFile(
    String path,
    List<int> data, {
    String mode = 'overwrite',
    bool finalizeOnClose = false,
    String? contentType,
    Map<String, String>? metadata,
  }) {
    lastFinalizeOnClose = finalizeOnClose;
    super.pipeFile(
      path,
      data,
      mode: mode,
      finalizeOnClose: finalizeOnClose,
      contentType: contentType,
      metadata: metadata,
    );
  }
}

class _StubClassifier extends BaseClassifier {
  _StubClassifier(this._handler) : super(model: 'stub');

  final ClassifierResponse Function(
    Object input,
    Map<String, ClassifierQuestion> questions,
  ) _handler;

  @override
  Future<ClassifierResponse> classify({
    required Object input,
    required Map<String, ClassifierQuestion> questions,
  }) async {
    return _handler(input, questions);
  }
}

void main() {
  group('Dec 11 Unit 5 parity (Integrations & Classifiers)', () {
    test('Firestore client info includes ADK & component tokens and respects emulator env', () {
      final String sessionUa = buildFirestoreClientInfoUserAgent(
        firestoreSessionComponent,
      );
      expect(sessionUa, contains('google-adk/$adkVersion'));
      expect(sessionUa, contains('google-adk-firestore-session/$adkVersion'));

      final String memUa = buildFirestoreClientInfoUserAgent(
        firestoreMemoryComponent,
      );
      expect(memUa, contains('google-adk-firestore-memory/$adkVersion'));

      final String emuUa = buildFirestoreClientInfoUserAgent(
        firestoreSessionComponent,
        environment: <String, String>{
          'FIRESTORE_EMULATOR_HOST': 'localhost:8080',
          'K_SERVICE': 'cloud-run-svc',
        },
      );
      expect(emuUa, isNot(contains('cloud_run')));
    });

    test('GcsBackendAdapter enforces gcsfs >= 2026.12.0 and sets finalizeOnClose', () async {
      final GcsBackendAdapter oldAdapter = GcsBackendAdapter(
        _VersionedGcsFs('2026.10.1'),
      );
      await expectLater(
        oldAdapter.createObject('bucket/obj.txt', <int>[1, 2]),
        throwsUnsupportedError,
      );

      final _VersionedGcsFs newFs = _VersionedGcsFs('2026.12.0');
      final GcsBackendAdapter newAdapter = GcsBackendAdapter(newFs);
      await newAdapter.createObject(
        'bucket/obj.txt',
        <int>[1, 2],
        contentType: 'text/plain',
      );
      expect(newFs.lastFinalizeOnClose, isTrue);
    });

    test('ClassifierNode supports multi-question maps, routeQuestion, routeFn, and callable questions', () async {
      await withTemporaryFeatureOverrideAsync<void>(
        FeatureName.classifier,
        true,
        () async {
          final _StubClassifier classifier = _StubClassifier(
            (Object input, Map<String, ClassifierQuestion> questions) {
              return ClassifierResponse(
                answers: <String, ClassifierAnswer>{
                  if (questions.containsKey('intent'))
                    'intent': ChoiceAnswer(
                      choice: 'billing',
                      probabilities: <String, double>{
                        'billing': 0.9,
                        'support': 0.1,
                      },
                      confidence: 0.9,
                    ),
                  if (questions.containsKey('urgent'))
                    'urgent': BinaryAnswer(probability: 0.85),
                },
              );
            },
          );

          final ClassifierNode multiNode = ClassifierNode(
            name: 'triage',
            classifier: classifier,
            questions: <String, ClassifierQuestion>{
              'intent': Choice(
                instructions: 'Pick intent',
                criteria: <String, Object?>{
                  'billing': 'billing',
                  'support': 'support',
                },
              ),
              'urgent': Binary(instructions: 'Is urgent?'),
            },
            routeQuestion: 'intent',
            answerKey: 'answers',
          );
          expect(multiNode.routes, <Object?>{'billing', 'support'});

          final WorkflowContext wfCtx = WorkflowContext();
          final Event ev = await multiNode.execute(wfCtx, 'invoice issue');
          expect(ev.actions.route, 'billing');
          expect(
            (wfCtx.state['answers'] as Map).keys,
            containsAll(<String>['intent', 'urgent']),
          );

          final ClassifierNode fnNode = ClassifierNode(
            name: 'fn_triage',
            classifier: classifier,
            questions: (_) => <String, ClassifierQuestion>{
              'intent': Choice(
                instructions: 'Pick intent',
                criteria: <String, Object?>{'billing': 'b', 'support': 's'},
              ),
              'urgent': Binary(instructions: 'Urgent?'),
            },
            routeFn: (ClassifierResponse resp, _) {
              final ChoiceAnswer? c = resp.answers['intent'] as ChoiceAnswer?;
              return c?.choice == 'billing' ? 'escalate' : 'normal';
            },
            routes: const <Object?>{'escalate', 'normal'},
          );
          final Event fnEv = await fnNode.execute(WorkflowContext(), 'refund');
          expect(fnEv.actions.route, 'escalate');
        },
      );
    });
  });
}
