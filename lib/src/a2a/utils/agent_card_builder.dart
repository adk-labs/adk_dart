/// Utilities for deriving A2A [AgentCard] metadata from ADK agents.
library;

import 'dart:async';

import '../../agents/base_agent.dart';
import '../../agents/llm_agent.dart';
import '../../agents/loop_agent.dart';
import '../../agents/parallel_agent.dart';
import '../../agents/sequential_agent.dart';
import '../../examples/example.dart';
import '../../tools/base_tool.dart';
import '../../tools/example_tool.dart';
import '../../types/content.dart';
import '../../workflow/workflow.dart';
import '../protocol.dart';

/// Builds protocol-level [AgentCard] objects from runtime agents.
class AgentCardBuilder {
  /// Creates an agent-card builder.
  AgentCardBuilder({
    required this._agent,
    String? rpcUrl,
    AgentCapabilities? capabilities,
    this.docUrl,
    this.provider,
    String? agentVersion,
    Map<String, A2aSecurityScheme>? securitySchemes,
    this._defaultSkillSecurity,
  }) : _rpcUrl = rpcUrl ?? 'http://localhost:80/a2a',
       _capabilities = capabilities ?? AgentCapabilities(streaming: true),
       _agentVersion = agentVersion ?? '0.0.1',
       _securitySchemes = securitySchemes ?? <String, A2aSecurityScheme>{};

  final BaseAgent _agent;
  final String _rpcUrl;
  final AgentCapabilities _capabilities;

  /// Optional documentation URL included in the generated card.
  final String? docUrl;

  /// Optional provider metadata included in the generated card.
  final AgentProvider? provider;
  final String _agentVersion;
  final Map<String, A2aSecurityScheme> _securitySchemes;
  final List<Map<String, List<String>>>? _defaultSkillSecurity;

  /// Builds the final [AgentCard] for the configured agent.
  ///
  /// Throws an [ArgumentError] when [_defaultSkillSecurity] references a
  /// security scheme name not declared in [_securitySchemes].
  Future<AgentCard> build() async {
    if (_defaultSkillSecurity != null && _defaultSkillSecurity.isNotEmpty) {
      for (final Map<String, List<String>> requirement
          in _defaultSkillSecurity) {
        for (final String schemeName in requirement.keys) {
          if (!_securitySchemes.containsKey(schemeName)) {
            throw ArgumentError(
              'Security requirement references undeclared security scheme '
              '"$schemeName". Declared schemes: '
              '${_securitySchemes.keys.join(', ')}.',
            );
          }
        }
      }
    }
    final List<AgentSkill> primarySkills = await _buildPrimarySkills(
      _agent,
      _defaultSkillSecurity,
    );
    final List<AgentSkill> subAgentSkills = await _buildSubAgentSkills(
      _agent,
      _defaultSkillSecurity,
    );

    return AgentCard(
      name: _agent.name,
      description: _agent.description.isNotEmpty
          ? _agent.description
          : 'An ADK Agent',
      docUrl: docUrl,
      url: _rpcUrl.replaceFirst(RegExp(r'/+$'), ''),
      version: _agentVersion,
      capabilities: _capabilities,
      skills: <AgentSkill>[...primarySkills, ...subAgentSkills],
      defaultInputModes: <String>['text/plain'],
      defaultOutputModes: <String>['text/plain'],
      supportsAuthenticatedExtendedCard: false,
      provider: provider,
      securitySchemes: _securitySchemes,
    );
  }
}

List<Object> _iterChildNodes(BaseAgent agent) {
  if (agent is Workflow) {
    return agent.nodes;
  }
  return agent.subAgents;
}

Future<List<AgentSkill>> _buildPrimarySkills(
  BaseAgent agent,
  List<Map<String, List<String>>>? defaultSkillSecurity,
) async {
  if (agent is LlmAgent) {
    return _buildLlmAgentSkills(agent, defaultSkillSecurity);
  }
  return _buildNonLlmAgentSkills(agent, defaultSkillSecurity);
}

Future<List<AgentSkill>> _buildLlmAgentSkills(
  LlmAgent agent,
  List<Map<String, List<String>>>? defaultSkillSecurity,
) async {
  final List<AgentSkill> skills = <AgentSkill>[];

  final String agentDescription = _buildAgentDescription(agent);
  final List<Map<String, Object?>> examples = await _extractExamplesFromAgent(
    agent,
  );

  skills.add(
    AgentSkill(
      id: agent.name,
      name: 'model',
      description: agentDescription,
      examples: _extractInputsFromExamples(examples),
      inputModes: _getInputModes(agent),
      outputModes: _getOutputModes(agent),
      tags: <String>['llm'],
      security: defaultSkillSecurity,
    ),
  );

  final List<AgentSkill> toolSkills = await _buildToolSkills(
    agent,
    defaultSkillSecurity,
  );
  skills.addAll(toolSkills);

  if (agent.planner != null) {
    skills.add(_buildPlannerSkill(agent, defaultSkillSecurity));
  }
  if (agent.codeExecutor != null) {
    skills.add(_buildCodeExecutorSkill(agent, defaultSkillSecurity));
  }

  return skills;
}

Future<List<AgentSkill>> _buildSubAgentSkills(
  BaseAgent agent,
  List<Map<String, List<String>>>? defaultSkillSecurity,
) async {
  final List<AgentSkill> subAgentSkills = <AgentSkill>[];
  for (final Object child in _iterChildNodes(agent)) {
    if (child is BaseAgent) {
      final List<AgentSkill> subSkills = await _buildPrimarySkills(
        child,
        defaultSkillSecurity,
      );
      for (final AgentSkill skill in subSkills) {
        subAgentSkills.add(
          AgentSkill(
            id: '${child.name}_${skill.id}',
            name: '${child.name}: ${skill.name}',
            description: skill.description,
            examples: skill.examples,
            inputModes: skill.inputModes,
            outputModes: skill.outputModes,
            tags: <String>['sub_agent:${child.name}', ...skill.tags],
            security: skill.security ?? defaultSkillSecurity,
          ),
        );
      }
    } else if (child is BaseNode) {
      subAgentSkills.add(
        AgentSkill(
          id: child.name,
          name: child.name,
          description: child.description.isNotEmpty
              ? child.description
              : 'Node: ${child.name}',
          tags: <String>['sub_agent:${child.name}', 'workflow'],
          security: defaultSkillSecurity,
        ),
      );
    }
  }

  return subAgentSkills;
}

Future<List<AgentSkill>> _buildToolSkills(
  LlmAgent agent,
  List<Map<String, List<String>>>? defaultSkillSecurity,
) async {
  final List<AgentSkill> toolSkills = <AgentSkill>[];
  final List<BaseTool> tools = await agent.canonicalTools();

  for (final BaseTool tool in tools) {
    if (tool is ExampleTool) {
      continue;
    }

    final String toolName = tool.name.isNotEmpty
        ? tool.name
        : tool.runtimeType.toString();
    final String description = tool.description.isNotEmpty
        ? tool.description
        : 'Tool: $toolName';

    toolSkills.add(
      AgentSkill(
        id: '${agent.name}-$toolName',
        name: toolName,
        description: description,
        tags: <String>['llm', 'tools'],
        security: defaultSkillSecurity,
      ),
    );
  }

  return toolSkills;
}

AgentSkill _buildPlannerSkill(
  LlmAgent agent,
  List<Map<String, List<String>>>? defaultSkillSecurity,
) {
  return AgentSkill(
    id: '${agent.name}-planner',
    name: 'planning',
    description: 'Can think about the tasks to do and make plans',
    tags: <String>['llm', 'planning'],
    security: defaultSkillSecurity,
  );
}

AgentSkill _buildCodeExecutorSkill(
  LlmAgent agent,
  List<Map<String, List<String>>>? defaultSkillSecurity,
) {
  return AgentSkill(
    id: '${agent.name}-code-executor',
    name: 'code-execution',
    description: 'Can execute code',
    tags: <String>['llm', 'code_execution'],
    security: defaultSkillSecurity,
  );
}

Future<List<AgentSkill>> _buildNonLlmAgentSkills(
  BaseAgent agent,
  List<Map<String, List<String>>>? defaultSkillSecurity,
) async {
  final String agentDescription = _buildAgentDescription(agent);
  final List<Map<String, Object?>> examples = await _extractExamplesFromAgent(
    agent,
  );

  final String agentType = _getAgentType(agent);
  final String agentName = _getAgentSkillName(agent);

  final List<AgentSkill> skills = <AgentSkill>[
    AgentSkill(
      id: agent.name,
      name: agentName,
      description: agentDescription,
      examples: _extractInputsFromExamples(examples),
      inputModes: _getInputModes(agent),
      outputModes: _getOutputModes(agent),
      tags: <String>[agentType],
      security: defaultSkillSecurity,
    ),
  ];

  final List<Object> children = _iterChildNodes(agent);
  if (children.isNotEmpty) {
    final AgentSkill? orchestrationSkill = _buildOrchestrationSkill(
      agent,
      agentType,
      defaultSkillSecurity,
    );
    if (orchestrationSkill != null) {
      skills.add(orchestrationSkill);
    }
  }

  return skills;
}

AgentSkill? _buildOrchestrationSkill(
  BaseAgent agent,
  String agentType,
  List<Map<String, List<String>>>? defaultSkillSecurity,
) {
  final List<Object> children = _iterChildNodes(agent);
  if (children.isEmpty) {
    return null;
  }

  final List<String> descriptions = children.map((Object child) {
    final (String name, String description) = switch (child) {
      BaseAgent a => (a.name, a.description),
      BaseNode n => (n.name, n.description),
      _ => ('$child', ''),
    };
    return '$name: ${description.isNotEmpty ? description : 'No description'}';
  }).toList();

  return AgentSkill(
    id: '${agent.name}-sub-agents',
    name: 'sub-agents',
    description: 'Orchestrates: ${descriptions.join('; ')}',
    tags: <String>[agentType, 'orchestration'],
    security: defaultSkillSecurity,
  );
}

String _getAgentType(BaseAgent agent) {
  if (agent is LlmAgent) {
    return 'llm';
  }
  if (agent is SequentialAgent) {
    return 'sequential_workflow';
  }
  if (agent is ParallelAgent) {
    return 'parallel_workflow';
  }
  if (agent is LoopAgent) {
    return 'loop_workflow';
  }
  if (agent is Workflow) {
    return 'graph_workflow';
  }
  return 'custom_agent';
}

String _getAgentSkillName(BaseAgent agent) {
  if (agent is LlmAgent) {
    return 'model';
  }
  if (agent is SequentialAgent ||
      agent is ParallelAgent ||
      agent is LoopAgent ||
      agent is Workflow) {
    return 'workflow';
  }
  return 'custom';
}

String _buildAgentDescription(BaseAgent agent) {
  final List<String> parts = <String>[];
  if (agent.description.isNotEmpty) {
    parts.add(agent.description);
  }

  if (agent is! LlmAgent) {
    final String? workflowDescription = _getWorkflowDescription(agent);
    if (workflowDescription != null) {
      parts.add(workflowDescription);
    }
  }

  if (parts.isEmpty) {
    return _getDefaultDescription(agent);
  }
  return parts.join(' ');
}

String? _getWorkflowDescription(BaseAgent agent) {
  if (_iterChildNodes(agent).isEmpty) {
    return null;
  }
  if (agent is SequentialAgent) {
    return _buildSequentialDescription(agent);
  }
  if (agent is ParallelAgent) {
    return _buildParallelDescription(agent);
  }
  if (agent is LoopAgent) {
    return _buildLoopDescription(agent);
  }
  if (agent is Workflow) {
    return _buildGraphWorkflowDescription(agent);
  }
  return null;
}

String _buildGraphWorkflowDescription(Workflow workflow) {
  final List<String> descriptions = <String>[];
  for (final Object node in _iterChildNodes(workflow)) {
    if (node is! BaseNode) {
      continue;
    }
    final String nodeDescription = node.description.isNotEmpty
        ? node.description.replaceFirst(RegExp(r'\.+$'), '')
        : 'execute the ${node.name} node';
    descriptions.add('${node.name}: $nodeDescription');
  }
  return 'This workflow orchestrates the following nodes: '
      '${descriptions.join('; ')}.';
}

String _buildSequentialDescription(SequentialAgent agent) {
  final List<String> descriptions = <String>[];
  for (int i = 0; i < agent.subAgents.length; i += 1) {
    final BaseAgent subAgent = agent.subAgents[i];
    final String subDescription = subAgent.description.isNotEmpty
        ? subAgent.description
        : 'execute the ${subAgent.name} agent';

    if (i == 0) {
      descriptions.add('First, this agent will $subDescription');
    } else if (i == agent.subAgents.length - 1) {
      descriptions.add('Finally, this agent will $subDescription');
    } else {
      descriptions.add('Then, this agent will $subDescription');
    }
  }
  return '${descriptions.join(' ')}.';
}

String _buildParallelDescription(ParallelAgent agent) {
  final List<String> descriptions = <String>[];
  for (int i = 0; i < agent.subAgents.length; i += 1) {
    final BaseAgent subAgent = agent.subAgents[i];
    final String subDescription = subAgent.description.isNotEmpty
        ? subAgent.description
        : 'execute the ${subAgent.name} agent';

    if (i == 0) {
      descriptions.add('This agent will $subDescription');
    } else if (i == agent.subAgents.length - 1) {
      descriptions.add('and $subDescription');
    } else {
      descriptions.add(', $subDescription');
    }
  }
  return '${descriptions.join(' ')} simultaneously.';
}

String _buildLoopDescription(LoopAgent agent) {
  final List<String> descriptions = <String>[];
  for (int i = 0; i < agent.subAgents.length; i += 1) {
    final BaseAgent subAgent = agent.subAgents[i];
    final String subDescription = subAgent.description.isNotEmpty
        ? subAgent.description
        : 'execute the ${subAgent.name} agent';

    if (i == 0) {
      descriptions.add('This agent will $subDescription');
    } else if (i == agent.subAgents.length - 1) {
      descriptions.add('and $subDescription');
    } else {
      descriptions.add(', $subDescription');
    }
  }

  final Object maxIterations = agent.maxIterations ?? 'unlimited';
  return '${descriptions.join(' ')} in a loop (max $maxIterations iterations).';
}

String _getDefaultDescription(BaseAgent agent) {
  if (agent is LlmAgent) {
    return 'An LLM-based agent';
  }
  if (agent is SequentialAgent) {
    return 'A sequential workflow agent';
  }
  if (agent is ParallelAgent) {
    return 'A parallel workflow agent';
  }
  if (agent is LoopAgent) {
    return 'A loop workflow agent';
  }
  if (agent is Workflow) {
    return 'A graph-based workflow agent';
  }
  return 'A custom agent';
}

List<String> _extractInputsFromExamples(List<Map<String, Object?>> examples) {
  final List<String> extracted = <String>[];

  for (final Map<String, Object?> example in examples) {
    final Object? input = example['input'];
    if (input is String && input.isNotEmpty) {
      extracted.add(input);
      continue;
    }

    if (input is Map) {
      final Object? parts = input['parts'];
      if (parts is List) {
        final List<String> texts = <String>[];
        for (final Object? part in parts) {
          if (part is Map && part['text'] != null) {
            texts.add('${part['text']}');
          }
        }
        if (texts.isNotEmpty) {
          extracted.add(texts.join('\n'));
          continue;
        }
      }
      if (input['text'] != null) {
        extracted.add('${input['text']}');
      }
    }
  }

  return extracted;
}

Future<List<Map<String, Object?>>> _extractExamplesFromAgent(
  BaseAgent agent,
) async {
  if (agent is! LlmAgent) {
    return <Map<String, Object?>>[];
  }

  try {
    final List tools = await agent.canonicalTools();
    for (final Object tool in tools) {
      if (tool is ExampleTool) {
        return _convertExampleToolExamples(tool);
      }
    }
  } catch (_) {
    // Examples come only from a declared ExampleTool.
  }

  return <Map<String, Object?>>[];
}

List<Map<String, Object?>> _convertExampleToolExamples(ExampleTool tool) {
  final Object examples = tool.examples;
  if (examples is List<Example>) {
    return examples.map((Example example) {
      return <String, Object?>{
        'input': _contentToSimpleMap(example.input),
        'output': example.output
            .map(_contentToSimpleMap)
            .toList(growable: false),
      };
    }).toList();
  }

  if (examples is List) {
    final List<Map<String, Object?>> converted = <Map<String, Object?>>[];
    for (final Object item in examples) {
      if (item is Map) {
        converted.add(
          item.map(
            (Object? key, Object? value) =>
                MapEntry<String, Object?>('$key', value),
          ),
        );
      }
    }
    return converted;
  }

  return <Map<String, Object?>>[];
}

Map<String, Object?> _contentToSimpleMap(Content content) {
  return <String, Object?>{
    if (content.role != null) 'role': content.role,
    'parts': content.parts
        .map((Part part) {
          final Map<String, Object?> mapped = <String, Object?>{};
          if (part.text != null) {
            mapped['text'] = part.text;
          }
          if (part.functionCall != null) {
            mapped['function_call'] = <String, Object?>{
              if (part.functionCall!.id != null) 'id': part.functionCall!.id,
              'name': part.functionCall!.name,
              'args': Map<String, dynamic>.from(part.functionCall!.args),
            };
          }
          if (part.functionResponse != null) {
            mapped['function_response'] = <String, Object?>{
              if (part.functionResponse!.id != null)
                'id': part.functionResponse!.id,
              'name': part.functionResponse!.name,
              'response': Map<String, dynamic>.from(
                part.functionResponse!.response,
              ),
            };
          }
          return mapped;
        })
        .toList(growable: false),
  };
}

List<String>? _getInputModes(BaseAgent agent) {
  if (agent is! LlmAgent) {
    return null;
  }
  return null;
}

List<String>? _getOutputModes(BaseAgent agent) {
  if (agent is! LlmAgent) {
    return null;
  }
  final List<String>? modalities =
      agent.generateContentConfig?.responseModalities;
  if (modalities == null || modalities.isEmpty) {
    return null;
  }
  return List<String>.from(modalities);
}
