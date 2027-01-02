/// Helpers for exposing ADK agents through the A2A application protocol.
library;

import 'dart:convert';
import 'dart:io';

import '../../agents/base_agent.dart';
import '../../runners/runner.dart';
import '../executor/a2a_agent_executor.dart';
import '../protocol.dart';
import 'agent_card_builder.dart';
import 'bounded_task_store.dart';

Future<AgentCard?> _loadAgentCard(Object? agentCard) async {
  if (agentCard == null) {
    return null;
  }

  if (agentCard is AgentCard) {
    return agentCard;
  }

  if (agentCard is String) {
    try {
      final String jsonText = await File(agentCard).readAsString();
      final Object? decoded = jsonDecode(jsonText);
      if (decoded is Map<String, Object?>) {
        return AgentCard.fromJson(decoded);
      }
      if (decoded is Map) {
        return AgentCard.fromJson(
          decoded.map(
            (Object? key, Object? value) =>
                MapEntry<String, Object?>('$key', value),
          ),
        );
      }
      throw FormatException('Agent card JSON must decode to an object.');
    } catch (error) {
      throw ArgumentError('Failed to load agent card from $agentCard: $error');
    }
  }

  throw ArgumentError(
    'agentCard must be AgentCard, file path string, or null.',
  );
}

/// The A2A application wrapper for [agent].
///
/// When [agentCard] is not provided, this generates one from [agent] and the
/// supplied network endpoint fields.
///
/// When neither [a2aTaskStore] nor [taskStore] is provided, creates a default
/// [BoundedA2aTaskStore] that returns each task only to the user who created
/// it, drops finished tasks an hour after they finish, and holds at most
/// 10,000 tasks.
Future<A2aApplication> toA2a(
  BaseAgent agent, {
  String host = 'localhost',
  int port = 8000,
  String protocol = 'http',
  String rpcPath = '',
  Object? agentCard,
  Runner? runner,
  Map<String, A2aTask>? taskStore,
  A2aTaskStore? a2aTaskStore,
  Object Function(Runner runner)? agentExecutorFactory,
  Map<String, A2aSecurityScheme>? securitySchemes,
  List<Map<String, List<String>>>? defaultSkillSecurity,
  Object? pushConfigStore,
  A2aApplicationLifespan? lifespan,
}) async {
  final Runner resolvedRunner =
      runner ?? InMemoryRunner(agent: agent, appName: agent.name);

  final String normalizedPath = rpcPath
      .replaceFirst(RegExp(r'^/+'), '')
      .replaceFirst(RegExp(r'/+$'), '');
  final String prefix = normalizedPath.isEmpty ? '' : '/$normalizedPath';
  final String rpcUrl = '$protocol://$host:$port$prefix/';

  final AgentCard? provided = await _loadAgentCard(agentCard);
  final Map<String, A2aSecurityScheme>? resolvedSecuritySchemes =
      provided != null ? null : securitySchemes;
  final List<Map<String, List<String>>>? resolvedDefaultSkillSecurity =
      provided != null ? null : defaultSkillSecurity;

  final AgentCardBuilder cardBuilder = AgentCardBuilder(
    agent: agent,
    rpcUrl: rpcUrl,
    securitySchemes: resolvedSecuritySchemes,
    defaultSkillSecurity: resolvedDefaultSkillSecurity,
  );

  final AgentCard finalCard = provided ?? await cardBuilder.build();

  final Object executor = agentExecutorFactory != null
      ? agentExecutorFactory(resolvedRunner)
      : A2aAgentExecutor(runner: resolvedRunner);

  final Map<String, A2aTask> backingTaskMap = taskStore ?? <String, A2aTask>{};
  final A2aTaskStore resolvedTaskStore =
      a2aTaskStore ??
      BoundedA2aTaskStore(InMemoryA2aTaskStore(tasks: backingTaskMap));

  return A2aApplication(
    agentCard: finalCard,
    executor: executor,
    taskStore: backingTaskMap,
    a2aTaskStore: resolvedTaskStore,
    pushConfigStore: pushConfigStore,
    lifespan: lifespan,
  );
}
