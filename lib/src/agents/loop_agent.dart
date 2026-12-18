/// Loop-based workflow agent implementations.
library;

import '../events/event.dart';
import 'agent_state.dart';
import 'base_agent.dart';
import 'invocation_context.dart';

/// Serialized resumability state for [LoopAgent].
class LoopAgentState extends BaseAgentState {
  /// Creates a loop-agent state snapshot.
  LoopAgentState({this.currentSubAgent = '', this.timesLooped = 0})
    : super(
        data: <String, Object?>{
          'current_sub_agent': currentSubAgent,
          'times_looped': timesLooped,
        },
      );

  /// Sub-agent currently selected for execution.
  final String currentSubAgent;

  /// Number of completed loop iterations.
  final int timesLooped;

  /// Creates a typed loop state from base [state] data.
  factory LoopAgentState.fromBase(BaseAgentState state) {
    final Map<String, Object?> json = state.toJson();
    return LoopAgentState(
      currentSubAgent: (json['current_sub_agent'] as String?) ?? '',
      timesLooped: (json['times_looped'] as int?) ?? 0,
    );
  }
}

/// Workflow agent that iterates through sub-agents repeatedly.
///
/// Execution stops when a sub-agent (or its agent callback) emits an event with
/// `actions.escalate == true`, or when [maxIterations] is reached.
///
/// ```dart
/// final drafter = LlmAgent(
///   name: 'drafter',
///   model: 'gemini-2.5-flash',
///   instruction: 'Refine the current answer.',
/// );
///
/// final refinementLoop = LoopAgent(
///   name: 'refinement_loop',
///   subAgents: [drafter],
///   maxIterations: 3,
/// );
/// ```
class LoopAgent extends BaseAgent {
  /// Creates a loop agent.
  LoopAgent({
    required super.name,
    super.description,
    super.subAgents,
    super.beforeAgentCallback,
    super.afterAgentCallback,
    this.maxIterations,
  });

  /// Maximum number of loop iterations.
  ///
  /// `null` indicates no iteration limit. A value of `0` or less runs the
  /// sub-agents zero times.
  final int? maxIterations;

  /// Returns a cloned loop agent with optional field overrides.
  @override
  LoopAgent clone({Map<String, Object?>? update}) {
    final Map<String, Object?> baseNormalized = normalizeCloneUpdate(update);
    final Map<String, Object?> cloneUpdate = <String, Object?>{
      for (final MapEntry<String, Object?> entry in baseNormalized.entries)
        (entry.key == 'max_iterations' ? 'maxIterations' : entry.key):
            entry.value,
    };
    validateCloneUpdateFields(
      update: cloneUpdate,
      allowedFields: <String>{
        ...BaseAgent.baseCloneUpdateFields,
        'maxIterations',
      },
    );

    final List<BaseAgent> clonedSubAgents = cloneSubAgentsField(cloneUpdate);
    final LoopAgent clonedAgent = LoopAgent(
      name: cloneFieldValue<String>(
        update: cloneUpdate,
        fieldName: 'name',
        currentValue: name,
      ),
      description: cloneFieldValue<String>(
        update: cloneUpdate,
        fieldName: 'description',
        currentValue: description,
      ),
      subAgents: <BaseAgent>[],
      beforeAgentCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'beforeAgentCallback',
        currentValue: beforeAgentCallback,
      ),
      afterAgentCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'afterAgentCallback',
        currentValue: afterAgentCallback,
      ),
      maxIterations: cloneFieldValue<int?>(
        update: cloneUpdate,
        fieldName: 'maxIterations',
        currentValue: maxIterations,
      ),
    );
    clonedAgent.subAgents = clonedSubAgents;
    relinkClonedSubAgents(clonedAgent);
    return clonedAgent;
  }

  /// Runs sub-agents in repeated loops until completion or stop conditions.
  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    if (context.isAborted || subAgents.isEmpty) {
      return;
    }

    final BaseAgentState? rawState = loadAgentState(context);
    final LoopAgentState? state = rawState == null
        ? null
        : LoopAgentState.fromBase(rawState);

    bool isResumingAtCurrentAgent = state != null;
    final (int timesLoopedStart, int startIndexStart) = _getStartState(state);
    int timesLooped = timesLoopedStart;
    int startIndex = startIndexStart;

    bool shouldExit = false;
    bool pauseInvocation = false;

    while ((maxIterations == null || timesLooped < maxIterations!) &&
        !(shouldExit || pauseInvocation)) {
      if (context.isAborted) {
        return;
      }
      for (int index = startIndex; index < subAgents.length; index += 1) {
        if (context.isAborted) {
          return;
        }
        final BaseAgent subAgent = subAgents[index];

        if (context.isResumable && !isResumingAtCurrentAgent) {
          context.setAgentState(
            name,
            agentState: LoopAgentState(
              currentSubAgent: subAgent.name,
              timesLooped: timesLooped,
            ),
          );
          yield createAgentStateEvent(context);
        }

        isResumingAtCurrentAgent = false;

        await for (final Event event in subAgent.runAsync(context)) {
          if (context.isAborted) {
            return;
          }
          yield event;
          if (event.actions.escalate == true) {
            shouldExit = true;
          }
          if (context.shouldPauseInvocation(event)) {
            pauseInvocation = true;
          }
        }

        if (context.endInvocation ||
            context.isAborted ||
            shouldExit ||
            pauseInvocation) {
          break;
        }
      }

      if (!pauseInvocation) {
        startIndex = 0;
        timesLooped += 1;
        context.resetSubAgentStates(name);

        if (context.endInvocation || context.isAborted) {
          return;
        }
      }
    }

    if (pauseInvocation) {
      return;
    }

    if (context.isResumable) {
      context.setAgentState(name, endOfAgent: true);
      yield createAgentStateEvent(context);
    }
  }

  /// Runs live mode using async loop execution semantics.
  @override
  Stream<Event> runLiveImpl(InvocationContext context) async* {
    await for (final Event event in runAsyncImpl(context)) {
      yield event;
    }
  }

  (int, int) _getStartState(LoopAgentState? state) {
    if (state == null) {
      return (0, 0);
    }

    int startIndex = 0;
    if (state.currentSubAgent.isNotEmpty) {
      final int index = subAgents.indexWhere(
        (BaseAgent subAgent) => subAgent.name == state.currentSubAgent,
      );
      if (index >= 0) {
        startIndex = index;
      }
    }
    return (state.timesLooped, startIndex);
  }
}
