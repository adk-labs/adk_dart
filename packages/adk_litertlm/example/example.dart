import 'package:adk_dart/adk_dart.dart';
import 'package:adk_litertlm/adk_litertlm.dart';
import 'package:litertlm_dart/litertlm_dart.dart';

/// Creates a local [LlmAgent] backed by [LiteRtLmModel] using [EngineConfig].
Future<void> main() async {
  final LiteRtLmModel model = LiteRtLmModel.fromConfig(
    EngineConfig(modelPath: '/path/to/model.litertlm'),
    model: 'gemma-4-e2b',
  );

  final LlmAgent agent = LlmAgent(
    name: 'local_agent',
    model: model,
    instruction: 'Help the user locally.',
  );

  print('Configured agent: ${agent.name}');
  await model.close();
}
