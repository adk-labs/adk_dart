/// LLM flow pipeline components and processors.
library;

import '../../agents/invocation_context.dart';
import '../../apps/compaction.dart' as app_compaction;
import '../../events/event.dart';
import '../../models/llm_request.dart';
import 'base_llm_flow.dart';

/// Runs token-threshold compaction before contents are prepared.
class CompactionRequestProcessor extends BaseLlmRequestProcessor {
  @override
  String get name => 'compaction';

  @override
  Stream<Event> runAsync(
    InvocationContext invocationContext,
    LlmRequest llmRequest,
  ) async* {
    final bool compacted = await app_compaction
        .runCompactionForTokenThresholdConfig(
          config: invocationContext.eventsCompactionConfig,
          session: invocationContext.session,
          sessionService: invocationContext.sessionService,
          agent: invocationContext.agent,
          agentName: invocationContext.agent.name,
          currentBranch: invocationContext.branch,
          isolationScope: invocationContext.isolationScope,
          abortSignal: invocationContext.onAbortSignal,
        );
    if (compacted) {
      invocationContext.tokenCompactionChecked = true;
    }
  }
}
