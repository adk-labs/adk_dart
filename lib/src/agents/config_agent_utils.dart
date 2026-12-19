/// Helpers for building runtime agents from YAML/JSON config files.
library;

import 'dart:convert';
import '../utils/platform_io/file_io.dart';

import '../models/base_llm.dart';
import '../models/llm_request.dart';
import '../tools/agent_tool.dart';
import '../tools/base_tool.dart';
import '../tools/base_toolset.dart';
import '../tools/bash_tool.dart';
import '../tools/exit_loop_tool.dart';
import '../tools/function_tool.dart';
import '../tools/tool_configs.dart';
import 'agent_config.dart';
import 'base_agent.dart';
import 'base_agent_config.dart';
import 'common_configs.dart';
import 'llm_agent.dart';
import 'llm_agent_config.dart';
import 'loop_agent.dart';
import 'loop_agent_config.dart';
import 'parallel_agent.dart';
import 'parallel_agent_config.dart';
import 'sequential_agent.dart';
import 'sequential_agent_config.dart';

/// Symbol resolver for fully-qualified names in config references.
typedef SymbolResolver = Object? Function(String fullyQualifiedName);

/// Factory for custom agent classes loaded from config.
typedef CustomAgentFactory =
    BaseAgent Function(
      BaseAgentConfig config,
      String configAbsPath,
      AgentConfigResolvers resolvers,
    );

const Set<String> _builtInAgentClasses = <String>{
  'Agent',
  'LlmAgent',
  'LoopAgent',
  'ParallelAgent',
  'SequentialAgent',
};

const Set<String> _blockedYamlKeys = <String>{'args'};

const Set<String> _mcpToolsetNames = <String>{
  'MCPToolset',
  'McpToolset',
  'google.adk.tools.MCPToolset',
  'google.adk.tools.McpToolset',
  'google.adk.tools.mcp_tool.MCPToolset',
  'google.adk.tools.mcp_tool.McpToolset',
  'google.adk.tools.mcp_tool.mcp_toolset.MCPToolset',
  'google.adk.tools.mcp_tool.mcp_toolset.McpToolset',
};

const Set<String> _builtinLlmAgentNames = <String>{
  'Agent',
  'LlmAgent',
  'google.adk.agents.Agent',
  'google.adk.agents.LlmAgent',
  'google.adk.agents.llm_agent.Agent',
  'google.adk.agents.llm_agent.LlmAgent',
};

const Set<String> _mcpToolsetConfigAllowedKeys = <String>{
  'stdio_server_params',
  'stdioServerParams',
  'stdio_connection_params',
  'stdioConnectionParams',
  'sse_connection_params',
  'sseConnectionParams',
  'streamable_http_connection_params',
  'streamableHttpConnectionParams',
  'tool_filter',
  'toolFilter',
  'tool_name_prefix',
  'toolNamePrefix',
  'disable_invocation_cache',
  'disableInvocationCache',
  'use_mcp_resources',
  'useMcpResources',
};

const Set<String> _blockedConfigModules = <String>{
  'builtins',
  'ctypes',
  'importlib',
  'io',
  'marshal',
  'multiprocessing',
  'os',
  'pathlib',
  'pickle',
  'pty',
  'runpy',
  'shlex',
  'shutil',
  'signal',
  'socket',
  'subprocess',
  'sys',
  'tempfile',
  'threading',
  'types',
  'webbrowser',
  'http',
  'urllib',
  'xmlrpc',
  'pdb',
  'code',
  'codeop',
  'compileall',
  'py_compile',
  'zipimport',
  'pkgutil',
  'inspect',
  'operator',
  'functools',
  'atexit',
  'gc',
  'linecache',
  'mmap',
  'posix',
  'nt',
  'pwd',
  'grp',
  'resource',
  'syslog',
  'termios',
  'tty',
  'fcntl',
  'select',
  'selectors',
  'asyncio',
  'concurrent',
  'ssl',
  'ftplib',
  'poplib',
  'imaplib',
  'smtplib',
  'telnetlib',
  'sqlite3',
  'dbm',
  'shelve',
  'tarfile',
  'zipfile',
  'gzip',
  'bz2',
  'lzma',
  'zlib',
  'trace',
  'timeit',
  'cProfile',
  'profile',
  'bdb',
  'faulthandler',
  'tracemalloc',
  'venv',
  'ensurepip',
  'site',
  'sysconfig',
  'platform',
  'locale',
  'gettext',
  'logging.config',
  'unittest',
  'doctest',
  'pydoc',
  'tkinter',
  'turtle',
  'idlelib',
  'curses',
  'msilib',
  'winreg',
  'winsound',
  'msvcrt',
  '_thread',
  '_io',
  '_ctypes',
  'posixpath',
  'ntpath',
  'genericpath',
  'dart:io',
  'dart:isolate',
  'dart:ffi',
  'dart:mirrors',
  'ruamel',
  'yaml',
  'anyio',
  'click',
  'dotenv',
  'graphviz',
  'uvicorn',
  'watchdog',
};

const List<String> _blockedConfigModulePrefixes = <String>[
  'google.adk.cli',
  'pydantic._internal',
  'pydantic.v1',
  'adk_dart.cli',
  'package:adk_dart/cli',
];

Never _raiseBlockedKey(String key, String filename) {
  throw ArgumentError(
    "Blocked key '$key' found in '$filename'. "
    "The '$key' field is not allowed in agent configurations "
    'because it can execute arbitrary code.',
  );
}

void _validateMcpToolsetArgs(Object? args) {
  if (args is! Map) {
    throw ArgumentError('McpToolset args must be a mapping.');
  }
  for (final MapEntry<Object?, Object?> entry in args.entries) {
    final String key = '${entry.key}';
    if (!_mcpToolsetConfigAllowedKeys.contains(key)) {
      throw ArgumentError('Unexpected field `$key` in McpToolset args.');
    }
    if ((key == 'tool_name_prefix' || key == 'toolNamePrefix') &&
        entry.value != null &&
        entry.value is! String) {
      throw ArgumentError('`$key` must be a String.');
    }
    if ((key == 'disable_invocation_cache' ||
            key == 'disableInvocationCache' ||
            key == 'use_mcp_resources' ||
            key == 'useMcpResources') &&
        entry.value != null &&
        entry.value is! bool) {
      throw ArgumentError('`$key` must be a bool.');
    }
    if ((key == 'stdio_server_params' ||
            key == 'stdioServerParams' ||
            key == 'stdio_connection_params' ||
            key == 'stdioConnectionParams' ||
            key == 'sse_connection_params' ||
            key == 'sseConnectionParams' ||
            key == 'streamable_http_connection_params' ||
            key == 'streamableHttpConnectionParams') &&
        entry.value != null &&
        entry.value is! Map) {
      throw ArgumentError('`$key` must be a mapping.');
    }
  }
}

void _checkNodeForBlockedKeys(Object? node, String filename) {
  if (node is Map) {
    for (final MapEntry<Object?, Object?> entry in node.entries) {
      final String key = '${entry.key}';
      if (_blockedYamlKeys.contains(key)) {
        _raiseBlockedKey(key, filename);
      }
      _checkNodeForBlockedKeys(entry.value, filename);
    }
    return;
  }
  if (node is List) {
    for (final Object? item in node) {
      _checkNodeForBlockedKeys(item, filename);
    }
  }
}

void _checkToolConfigsForBlockedKeys(List<Object?> tools, String filename) {
  for (final Object? tool in tools) {
    if (tool is! Map) {
      _checkNodeForBlockedKeys(tool, filename);
      continue;
    }
    final Object? toolName = tool['name'];
    final bool isMcpToolset =
        toolName is String && _mcpToolsetNames.contains(toolName);
    for (final MapEntry<Object?, Object?> entry in tool.entries) {
      final String key = '${entry.key}';
      if (!_blockedYamlKeys.contains(key)) {
        _checkNodeForBlockedKeys(entry.value, filename);
        continue;
      }
      if (!isMcpToolset) {
        _raiseBlockedKey(key, filename);
      }
      try {
        _validateMcpToolsetArgs(entry.value);
      } on ArgumentError catch (error) {
        throw ArgumentError(
          "Invalid '$key' for safe built-in tool '$toolName' "
          "in '$filename': ${error.message}",
        );
      }
    }
  }
}

void _checkConfigForBlockedKeys(Object? node, String filename) {
  if (node is! Map) {
    _checkNodeForBlockedKeys(node, filename);
    return;
  }
  final Object? rawAgentClass =
      node['agent_class'] ?? node['agentClass'] ?? 'LlmAgent';
  final bool isBuiltinLlmAgent =
      rawAgentClass is String && _builtinLlmAgentNames.contains(rawAgentClass);
  for (final MapEntry<Object?, Object?> entry in node.entries) {
    final String key = '${entry.key}';
    final Object? value = entry.value;
    if (key == 'tools' && isBuiltinLlmAgent && value is List) {
      _checkToolConfigsForBlockedKeys(value.cast<Object?>(), filename);
    } else if (_blockedYamlKeys.contains(key)) {
      _raiseBlockedKey(key, filename);
    } else {
      _checkNodeForBlockedKeys(value, filename);
    }
  }
}

void _enforceYamlKeyDenylist(Object? node, {String filename = '<root>'}) {
  _checkConfigForBlockedKeys(node, filename);
}

void _validateSymbolReference(String name) {
  final String trimmed = name.trim();
  if (trimmed.isEmpty) {
    throw ArgumentError('Invalid fully qualified name: $name');
  }
  final List<String> parts = trimmed.split('.');
  final String symbolName = parts.last;
  if (trimmed.startsWith('_') || symbolName.startsWith('_')) {
    throw ArgumentError(
      "Private symbol '$name' cannot be referenced from agent config.",
    );
  }
  if ((trimmed.startsWith('google.adk.') ||
          trimmed.startsWith('adk_dart.') ||
          trimmed.startsWith('package:adk_dart/')) &&
      parts.any((String segment) => segment.startsWith('_'))) {
    throw ArgumentError(
      "Private ADK module or symbol '$name' cannot be referenced from agent "
      'config.',
    );
  }
  final String topLevel = parts.first;
  if (_blockedConfigModules.contains(trimmed) ||
      _blockedConfigModules.contains(topLevel) ||
      _blockedConfigModules.any(
        (String blocked) => trimmed.startsWith('$blocked.'),
      ) ||
      _blockedConfigModulePrefixes.any(
        (String prefix) =>
            trimmed == prefix ||
            trimmed.startsWith('$prefix.') ||
            trimmed.startsWith('$prefix/'),
      )) {
    throw ArgumentError(
      "Module or symbol '$name' is not allowed in declarative agent configs.",
    );
  }
}

/// Resolver bundle used while constructing agents from config.
class AgentConfigResolvers {
  /// Creates a resolver bundle.
  AgentConfigResolvers({
    this.symbolResolver,
    Map<String, Object?>? symbols,
    Map<String, CustomAgentFactory>? customAgentFactories,
  }) : symbols = symbols ?? <String, Object?>{},
       customAgentFactories =
           customAgentFactories ?? <String, CustomAgentFactory>{};

  /// Optional dynamic symbol resolver.
  final SymbolResolver? symbolResolver;

  /// Static symbol table keyed by fully-qualified names.
  final Map<String, Object?> symbols;

  /// Custom agent factories keyed by class name.
  final Map<String, CustomAgentFactory> customAgentFactories;

  /// Resolves [name] using static symbols first, then [symbolResolver].
  Object? resolveSymbol(String name) {
    if (symbols.containsKey(name)) {
      return symbols[name];
    }
    return symbolResolver?.call(name);
  }
}

/// Builds a root [BaseAgent] from a config file at [configPath].
BaseAgent fromConfig(String configPath, {AgentConfigResolvers? resolvers}) {
  final String absPath = absoluteFilePath(configPath);
  final AgentConfig config = _loadConfigFromPath(absPath);
  final AgentConfigResolvers resolvedResolvers =
      resolvers ?? AgentConfigResolvers();
  return _buildAgentFromConfig(config.root, absPath, resolvedResolvers);
}

AgentConfig _loadConfigFromPath(String configPath) {
  final String content = readFileAsStringOrThrowSync(
    configPath,
    notFoundMessage: 'Config file not found',
  );
  final Object? decoded = _decodeConfigDocument(content);
  if (decoded is! Map) {
    throw ArgumentError('Agent config must decode into a mapping.');
  }
  _enforceYamlKeyDenylist(decoded, filename: configPath);
  final Map<String, Object?> json = decoded.map(
    (Object? key, Object? value) => MapEntry('$key', value),
  );
  return AgentConfig.fromJson(json);
}

/// Resolves a fully-qualified symbol [name] using [resolvers].
Object? resolveFullyQualifiedName(
  String name, {
  required AgentConfigResolvers resolvers,
}) {
  _validateSymbolReference(name);
  final Object? value = resolvers.resolveSymbol(name);
  if (value != null) {
    return value;
  }
  if (name == 'exit_loop' || name.endsWith('.exit_loop')) {
    return FunctionTool(
      func: exitLoop,
      name: 'exit_loop',
      description: 'Exits the current loop.',
    );
  }
  throw ArgumentError('Invalid fully qualified name: $name');
}

/// Resolves an [AgentRefConfig] into a concrete [BaseAgent].
BaseAgent resolveAgentReference(
  AgentRefConfig refConfig,
  String referencingAgentConfigAbsPath, {
  required AgentConfigResolvers resolvers,
}) {
  if (refConfig.configPath != null) {
    final String configuredPath = refConfig.configPath!;
    final String targetPath = _isAbsolutePath(configuredPath)
        ? configuredPath
        : _joinPath(
            parentDirPath(referencingAgentConfigAbsPath),
            configuredPath,
          );
    return fromConfig(targetPath, resolvers: resolvers);
  }

  if (refConfig.code != null) {
    return _resolveAgentCodeReference(refConfig.code!, resolvers: resolvers);
  }

  throw ArgumentError(
    'AgentRefConfig must have either `code` or `config_path`.',
  );
}

/// Resolves a [CodeConfig] reference, applying configured arguments.
Object? resolveCodeReference(
  CodeConfig codeConfig, {
  required AgentConfigResolvers resolvers,
}) {
  if (codeConfig.name.trim().isEmpty) {
    throw ArgumentError('Invalid CodeConfig.');
  }

  final Object? obj = resolveFullyQualifiedName(
    codeConfig.name,
    resolvers: resolvers,
  );
  if (obj is Function && codeConfig.args.isNotEmpty) {
    final List<Object?> positional = <Object?>[];
    final Map<Symbol, Object?> named = <Symbol, Object?>{};
    for (final ArgumentConfig arg in codeConfig.args) {
      if (arg.name == null || arg.name!.isEmpty) {
        positional.add(arg.value);
      } else {
        named[Symbol(arg.name!)] = arg.value;
      }
    }
    return Function.apply(obj, positional, named);
  }
  return obj;
}

/// Resolves callback code references into executable callback objects.
List<Object?> resolveCallbacks(
  List<CodeConfig> callbacksConfig, {
  required AgentConfigResolvers resolvers,
}) {
  return callbacksConfig
      .map(
        (CodeConfig config) =>
            resolveCodeReference(config, resolvers: resolvers),
      )
      .toList(growable: false);
}

BaseAgent _buildAgentFromConfig(
  BaseAgentConfig config,
  String configAbsPath,
  AgentConfigResolvers resolvers,
) {
  final String agentClass = _normalizeAgentClassName(config.agentClass);
  final BaseAgentConfig normalized = _normalizeConfigForAgentClass(
    config,
    agentClass,
  );
  return switch (agentClass) {
    'LlmAgent' => _buildLlmAgent(
      normalized as LlmAgentConfig,
      configAbsPath,
      resolvers,
    ),
    'LoopAgent' => _buildLoopAgent(
      normalized as LoopAgentConfig,
      configAbsPath,
      resolvers,
    ),
    'ParallelAgent' => _buildParallelAgent(
      normalized as ParallelAgentConfig,
      configAbsPath,
      resolvers,
    ),
    'SequentialAgent' => _buildSequentialAgent(
      normalized as SequentialAgentConfig,
      configAbsPath,
      resolvers,
    ),
    _ => _buildCustomAgent(normalized, configAbsPath, resolvers),
  };
}

BaseAgentConfig _normalizeConfigForAgentClass(
  BaseAgentConfig config,
  String agentClass,
) {
  final Map<String, Object?> json = config.toJson();
  return switch (agentClass) {
    'LlmAgent' =>
      config is LlmAgentConfig ? config : LlmAgentConfig.fromJson(json),
    'LoopAgent' =>
      config is LoopAgentConfig ? config : LoopAgentConfig.fromJson(json),
    'ParallelAgent' =>
      config is ParallelAgentConfig
          ? config
          : ParallelAgentConfig.fromJson(json),
    'SequentialAgent' =>
      config is SequentialAgentConfig
          ? config
          : SequentialAgentConfig.fromJson(json),
    _ => config,
  };
}

BaseAgent _buildCustomAgent(
  BaseAgentConfig config,
  String configAbsPath,
  AgentConfigResolvers resolvers,
) {
  final String configuredName = config.agentClass.trim().isEmpty
      ? 'LlmAgent'
      : config.agentClass.trim();
  _validateSymbolReference(configuredName);
  final String shortName = configuredName.split('.').last;
  final CustomAgentFactory? factory =
      resolvers.customAgentFactories[configuredName] ??
      resolvers.customAgentFactories[shortName];
  if (factory != null) {
    return factory(config, configAbsPath, resolvers);
  }

  final Object? resolvedFactory =
      resolvers.resolveSymbol(configuredName) ??
      resolvers.resolveSymbol(shortName);
  if (resolvedFactory is CustomAgentFactory) {
    return resolvedFactory(config, configAbsPath, resolvers);
  }

  final String displayName = configuredName;
  throw ArgumentError(
    'Invalid agent class `$displayName`. Register it in AgentConfigResolvers.customAgentFactories.',
  );
}

String _normalizeAgentClassName(String agentClass) {
  final String trimmed = agentClass.trim();
  if (trimmed.isEmpty || trimmed == 'Agent') {
    return 'LlmAgent';
  }

  if (_builtInAgentClasses.contains(trimmed)) {
    return trimmed;
  }
  final String shortName = trimmed.split('.').last;
  if (shortName == 'Agent' &&
      (trimmed == 'google.adk.agents.Agent' ||
          trimmed == 'google.adk.agents.llm_agent.Agent')) {
    return 'LlmAgent';
  }
  if (_builtInAgentClasses.contains(shortName) && shortName != 'Agent') {
    return shortName;
  }
  return trimmed;
}

BaseAgent _buildLoopAgent(
  LoopAgentConfig config,
  String configAbsPath,
  AgentConfigResolvers resolvers,
) {
  final _BaseAgentConstructorArgs args = _createBaseAgentArgs(
    config,
    configAbsPath,
    resolvers,
  );
  return LoopAgent(
    name: config.name,
    description: config.description,
    subAgents: args.subAgents,
    beforeAgentCallback: args.beforeAgentCallbacks,
    afterAgentCallback: args.afterAgentCallbacks,
    maxIterations: config.maxIterations,
  );
}

BaseAgent _buildParallelAgent(
  ParallelAgentConfig config,
  String configAbsPath,
  AgentConfigResolvers resolvers,
) {
  final _BaseAgentConstructorArgs args = _createBaseAgentArgs(
    config,
    configAbsPath,
    resolvers,
  );
  return ParallelAgent(
    name: config.name,
    description: config.description,
    subAgents: args.subAgents,
    beforeAgentCallback: args.beforeAgentCallbacks,
    afterAgentCallback: args.afterAgentCallbacks,
  );
}

BaseAgent _buildSequentialAgent(
  SequentialAgentConfig config,
  String configAbsPath,
  AgentConfigResolvers resolvers,
) {
  final _BaseAgentConstructorArgs args = _createBaseAgentArgs(
    config,
    configAbsPath,
    resolvers,
  );
  return SequentialAgent(
    name: config.name,
    description: config.description,
    subAgents: args.subAgents,
    beforeAgentCallback: args.beforeAgentCallbacks,
    afterAgentCallback: args.afterAgentCallbacks,
  );
}

BaseAgent _buildLlmAgent(
  LlmAgentConfig config,
  String configAbsPath,
  AgentConfigResolvers resolvers,
) {
  final _BaseAgentConstructorArgs args = _createBaseAgentArgs(
    config,
    configAbsPath,
    resolvers,
  );

  final Object model = config.modelCode != null
      ? resolveCodeReference(config.modelCode!, resolvers: resolvers) ?? ''
      : (config.model ?? '');
  if (model is! String && model is! BaseLlm) {
    throw ArgumentError(
      'Resolved model must be String or BaseLlm, got `${model.runtimeType}`.',
    );
  }

  return LlmAgent(
    name: config.name,
    description: config.description,
    subAgents: args.subAgents,
    beforeAgentCallback: args.beforeAgentCallbacks,
    afterAgentCallback: args.afterAgentCallbacks,
    model: model,
    instruction: config.instruction,
    staticInstruction: config.staticInstruction,
    disallowTransferToParent: config.disallowTransferToParent ?? false,
    disallowTransferToPeers: config.disallowTransferToPeers ?? false,
    mode: config.mode,
    includeContents: config.includeContents,
    inputSchema: config.inputSchema == null
        ? null
        : resolveCodeReference(config.inputSchema!, resolvers: resolvers),
    outputSchema: config.outputSchema == null
        ? null
        : resolveCodeReference(config.outputSchema!, resolvers: resolvers),
    outputKey: config.outputKey,
    tools: config.tools
        .map(
          (ToolConfig toolConfig) =>
              _resolveTool(toolConfig, configAbsPath, resolvers),
        )
        .toList(growable: false),
    beforeModelCallback: config.beforeModelCallbacks.isEmpty
        ? null
        : resolveCallbacks(config.beforeModelCallbacks, resolvers: resolvers),
    afterModelCallback: config.afterModelCallbacks.isEmpty
        ? null
        : resolveCallbacks(config.afterModelCallbacks, resolvers: resolvers),
    beforeToolCallback: config.beforeToolCallbacks.isEmpty
        ? null
        : resolveCallbacks(config.beforeToolCallbacks, resolvers: resolvers),
    afterToolCallback: config.afterToolCallbacks.isEmpty
        ? null
        : resolveCallbacks(config.afterToolCallbacks, resolvers: resolvers),
    generateContentConfig: config.generateContentConfig == null
        ? null
        : _toGenerateContentConfig(config.generateContentConfig!),
  );
}

Object _resolveTool(
  ToolConfig toolConfig,
  String configAbsPath,
  AgentConfigResolvers resolvers,
) {
  if (toolConfig.name == 'AgentTool' ||
      toolConfig.name == 'google.adk.tools.agent_tool.AgentTool' ||
      toolConfig.name == 'adk_dart.AgentTool') {
    return AgentTool.fromConfig(
      toolConfig.args ?? ToolArgsConfig(),
      configAbsPath: configAbsPath,
      resolvers: resolvers,
    );
  }
  if (toolConfig.name == 'ExecuteBashTool' ||
      toolConfig.name == 'google.adk.tools.bash_tool.ExecuteBashTool' ||
      toolConfig.name == 'adk_dart.ExecuteBashTool') {
    return ExecuteBashTool.fromConfig(
      toolConfig.args ?? ToolArgsConfig(),
      configAbsPath,
    );
  }
  final Object obj = resolveFullyQualifiedName(
    toolConfig.name,
    resolvers: resolvers,
  )!;
  if (obj is BaseTool || obj is BaseToolset) {
    return obj;
  }
  if (obj is Function) {
    if (toolConfig.args != null) {
      return Function.apply(obj, <Object?>[toolConfig.args]);
    }
    return obj;
  }
  throw ArgumentError('Invalid tool config `${toolConfig.name}`.');
}

BaseAgent _resolveAgentCodeReference(
  String code, {
  required AgentConfigResolvers resolvers,
}) {
  if (!code.contains('.')) {
    throw ArgumentError('Invalid code reference: $code');
  }
  final Object? obj = resolveFullyQualifiedName(code, resolvers: resolvers);
  if (obj is Function) {
    throw ArgumentError('Invalid agent reference to a callable: $code');
  }
  if (obj is! BaseAgent) {
    throw ArgumentError(
      'Invalid agent reference to a non-agent instance: $code',
    );
  }
  return obj;
}

GenerateContentConfig _toGenerateContentConfig(Map<String, Object?> map) {
  final double? temperature = _readDoubleField(
    map,
    'temperature',
    'temperature',
  );
  final double? topP = _readDoubleField(map, 'topP', 'top_p');
  final int? topK = _readIntField(map, 'topK', 'top_k');
  final int? maxOutputTokens = _readIntField(
    map,
    'maxOutputTokens',
    'max_output_tokens',
  );
  final double? frequencyPenalty = _readDoubleField(
    map,
    'frequencyPenalty',
    'frequency_penalty',
  );
  final double? presencePenalty = _readDoubleField(
    map,
    'presencePenalty',
    'presence_penalty',
  );
  final int? seed = _readIntField(map, 'seed', 'seed');
  final int? candidateCount = _readIntField(
    map,
    'candidateCount',
    'candidate_count',
  );
  final bool? responseLogprobs = _readBoolField(
    map,
    'responseLogprobs',
    'response_logprobs',
  );
  final int? logprobs = _readIntField(map, 'logprobs', 'logprobs');
  final List<String> stopSequences = _readStringListField(
    map,
    'stopSequences',
    'stop_sequences',
  );

  final GenerateContentConfig config = GenerateContentConfig(
    systemInstruction:
        map['systemInstruction'] as String? ??
        map['system_instruction'] as String?,
    temperature: temperature,
    topP: topP,
    topK: topK,
    maxOutputTokens: maxOutputTokens,
    stopSequences: stopSequences,
    frequencyPenalty: frequencyPenalty,
    presencePenalty: presencePenalty,
    seed: seed,
    candidateCount: candidateCount,
    responseLogprobs: responseLogprobs,
    logprobs: logprobs,
    responseSchema: map['responseSchema'] ?? map['response_schema'],
    responseJsonSchema:
        map['responseJsonSchema'] ?? map['response_json_schema'],
    responseMimeType:
        map['responseMimeType'] as String? ??
        map['response_mime_type'] as String?,
    thinkingConfig: map['thinkingConfig'] ?? map['thinking_config'],
    cachedContent:
        map['cachedContent'] as String? ?? map['cached_content'] as String?,
  );

  final Object? labels = map['labels'];
  if (labels is Map) {
    config.labels = labels.map(
      (Object? key, Object? value) => MapEntry('$key', '$value'),
    );
  }
  return config;
}

Object? _readField(Map<String, Object?> map, String camelKey, String snakeKey) {
  if (map.containsKey(camelKey)) {
    return map[camelKey];
  }
  if (map.containsKey(snakeKey)) {
    return map[snakeKey];
  }
  return null;
}

double? _readDoubleField(
  Map<String, Object?> map,
  String camelKey,
  String snakeKey,
) {
  final Object? value = _readField(map, camelKey, snakeKey);
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value);
  }
  return null;
}

int? _readIntField(Map<String, Object?> map, String camelKey, String snakeKey) {
  final Object? value = _readField(map, camelKey, snakeKey);
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value);
  }
  return null;
}

bool? _readBoolField(
  Map<String, Object?> map,
  String camelKey,
  String snakeKey,
) {
  final Object? value = _readField(map, camelKey, snakeKey);
  if (value is bool) {
    return value;
  }
  if (value is String) {
    final String normalized = value.trim().toLowerCase();
    if (normalized == 'true') {
      return true;
    }
    if (normalized == 'false') {
      return false;
    }
  }
  if (value is num) {
    if (value == 0) {
      return false;
    }
    if (value == 1) {
      return true;
    }
  }
  return null;
}

List<String> _readStringListField(
  Map<String, Object?> map,
  String camelKey,
  String snakeKey,
) {
  final Object? value = _readField(map, camelKey, snakeKey);
  if (value is List) {
    return value.map((Object? item) => '$item').toList(growable: false);
  }
  return <String>[];
}

class _BaseAgentConstructorArgs {
  _BaseAgentConstructorArgs({
    required this.subAgents,
    required this.beforeAgentCallbacks,
    required this.afterAgentCallbacks,
  });

  final List<BaseAgent> subAgents;
  final Object? beforeAgentCallbacks;
  final Object? afterAgentCallbacks;
}

_BaseAgentConstructorArgs _createBaseAgentArgs(
  BaseAgentConfig config,
  String configAbsPath,
  AgentConfigResolvers resolvers,
) {
  final List<BaseAgent> subAgents = config.subAgents
      .map(
        (AgentRefConfig subAgentConfig) => resolveAgentReference(
          subAgentConfig,
          configAbsPath,
          resolvers: resolvers,
        ),
      )
      .toList(growable: false);

  final Object? beforeCallbacks = config.beforeAgentCallbacks.isEmpty
      ? null
      : resolveCallbacks(config.beforeAgentCallbacks, resolvers: resolvers);
  final Object? afterCallbacks = config.afterAgentCallbacks.isEmpty
      ? null
      : resolveCallbacks(config.afterAgentCallbacks, resolvers: resolvers);

  return _BaseAgentConstructorArgs(
    subAgents: subAgents,
    beforeAgentCallbacks: beforeCallbacks,
    afterAgentCallbacks: afterCallbacks,
  );
}

Object? _decodeConfigDocument(String content) {
  final String trimmed = content.trim();
  if (trimmed.isEmpty) {
    return <String, Object?>{};
  }

  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    return jsonDecode(trimmed);
  }

  return _SimpleYamlDecoder().decode(trimmed);
}

bool _isAbsolutePath(String path) {
  if (path.startsWith(platformPathSeparator)) {
    return true;
  }
  return RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);
}

String _joinPath(String left, String right) {
  if (left.endsWith(platformPathSeparator)) {
    return '$left$right';
  }
  return '$left$platformPathSeparator$right';
}

class _SimpleYamlDecoder {
  Object? decode(String source) {
    final List<_YamlLine> lines = _toLines(source);
    if (lines.isEmpty) {
      return <String, Object?>{};
    }
    final int start = _skipIgnorableLines(lines, 0);
    if (start >= lines.length) {
      return <String, Object?>{};
    }
    final _ParseResult result = _parseBlock(lines, start, lines[start].indent);
    return result.value;
  }

  List<_YamlLine> _toLines(String source) {
    final List<_YamlLine> lines = <_YamlLine>[];
    for (String line in const LineSplitter().convert(source)) {
      final String raw = line.trimRight();
      final String text = raw.trimLeft();
      final int indent = raw.length - text.length;
      lines.add(
        _YamlLine(
          indent: indent,
          text: text,
          raw: raw,
          isBlank: text.isEmpty,
          isComment: text.startsWith('#'),
        ),
      );
    }
    return lines;
  }

  int _skipIgnorableLines(List<_YamlLine> lines, int index) {
    int cursor = index;
    while (cursor < lines.length &&
        (lines[cursor].isBlank || lines[cursor].isComment)) {
      cursor += 1;
    }
    return cursor;
  }

  _ParseResult _parseBlock(List<_YamlLine> lines, int index, int indent) {
    final int start = _skipIgnorableLines(lines, index);
    if (start >= lines.length) {
      return _ParseResult(<String, Object?>{}, index);
    }
    final _YamlLine line = lines[start];
    if (line.text.startsWith('- ')) {
      return _parseList(lines, start, indent);
    }
    return _parseMap(lines, start, indent);
  }

  _ParseResult _parseMap(List<_YamlLine> lines, int index, int indent) {
    final Map<String, Object?> map = <String, Object?>{};
    int cursor = index;

    while (cursor < lines.length) {
      cursor = _skipIgnorableLines(lines, cursor);
      if (cursor >= lines.length) {
        break;
      }
      final _YamlLine line = lines[cursor];
      if (line.indent < indent) {
        break;
      }
      if (line.indent != indent) {
        throw FormatException('Invalid YAML indentation near `${line.text}`.');
      }
      if (line.text.startsWith('- ')) {
        break;
      }
      final int split = line.text.indexOf(':');
      if (split <= 0) {
        throw FormatException('Invalid YAML mapping line `${line.text}`.');
      }
      final String key = line.text.substring(0, split).trim();
      final String rawValue = line.text.substring(split + 1).trim();
      cursor += 1;

      final _BlockScalarHeader? blockScalar = _parseBlockScalarHeader(rawValue);
      if (blockScalar != null) {
        final _ParseResult parsed = _parseBlockScalar(
          lines,
          cursor,
          indent,
          blockScalar,
        );
        map[key] = parsed.value;
        cursor = parsed.nextIndex;
        continue;
      }

      if (rawValue.isEmpty) {
        final int nestedStart = _skipIgnorableLines(lines, cursor);
        if (nestedStart < lines.length && lines[nestedStart].indent > indent) {
          final _ParseResult nested = _parseBlock(
            lines,
            nestedStart,
            lines[nestedStart].indent,
          );
          map[key] = nested.value;
          cursor = nested.nextIndex;
        } else {
          map[key] = <String, Object?>{};
        }
      } else {
        map[key] = _parseScalar(rawValue);
      }
    }

    return _ParseResult(map, cursor);
  }

  _ParseResult _parseList(List<_YamlLine> lines, int index, int indent) {
    final List<Object?> values = <Object?>[];
    int cursor = index;

    while (cursor < lines.length) {
      cursor = _skipIgnorableLines(lines, cursor);
      if (cursor >= lines.length) {
        break;
      }
      final _YamlLine line = lines[cursor];
      if (line.indent < indent) {
        break;
      }
      if (line.indent != indent || !line.text.startsWith('- ')) {
        break;
      }
      final String itemText = line.text.substring(2).trim();
      cursor += 1;

      final _BlockScalarHeader? itemBlockScalar = _parseBlockScalarHeader(
        itemText,
      );
      if (itemBlockScalar != null) {
        final _ParseResult parsed = _parseBlockScalar(
          lines,
          cursor,
          indent,
          itemBlockScalar,
        );
        values.add(parsed.value);
        cursor = parsed.nextIndex;
        continue;
      }

      if (itemText.isEmpty) {
        final int nestedStart = _skipIgnorableLines(lines, cursor);
        if (nestedStart < lines.length && lines[nestedStart].indent > indent) {
          final _ParseResult nested = _parseBlock(
            lines,
            nestedStart,
            lines[nestedStart].indent,
          );
          values.add(nested.value);
          cursor = nested.nextIndex;
        } else {
          values.add(null);
        }
        continue;
      }

      final int split = itemText.indexOf(':');
      if (split > 0) {
        final String key = itemText.substring(0, split).trim();
        final String rawValue = itemText.substring(split + 1).trim();
        final Map<String, Object?> itemMap = <String, Object?>{};

        final _BlockScalarHeader? blockScalar = _parseBlockScalarHeader(
          rawValue,
        );
        if (blockScalar != null) {
          final _ParseResult parsed = _parseBlockScalar(
            lines,
            cursor,
            indent,
            blockScalar,
          );
          itemMap[key] = parsed.value;
          cursor = parsed.nextIndex;
        } else if (rawValue.isEmpty) {
          final int nestedStart = _skipIgnorableLines(lines, cursor);
          if (nestedStart < lines.length &&
              lines[nestedStart].indent > indent) {
            final _ParseResult nested = _parseBlock(
              lines,
              nestedStart,
              lines[nestedStart].indent,
            );
            itemMap[key] = nested.value;
            cursor = nested.nextIndex;
          } else {
            itemMap[key] = <String, Object?>{};
          }
        } else {
          itemMap[key] = _parseScalar(rawValue);
        }

        final int restStart = _skipIgnorableLines(lines, cursor);
        if (restStart < lines.length &&
            lines[restStart].indent > indent &&
            !lines[restStart].text.startsWith('- ')) {
          final _ParseResult rest = _parseMap(
            lines,
            restStart,
            lines[restStart].indent,
          );
          final Object? value = rest.value;
          if (value is Map<String, Object?>) {
            itemMap.addAll(value);
            cursor = rest.nextIndex;
          }
        }

        values.add(itemMap);
        continue;
      }

      values.add(_parseScalar(itemText));
    }

    return _ParseResult(values, cursor);
  }

  _BlockScalarHeader? _parseBlockScalarHeader(String text) {
    if (text.isEmpty) {
      return null;
    }
    final bool? folded = switch (text[0]) {
      '|' => false,
      '>' => true,
      _ => null,
    };
    if (folded == null) {
      return null;
    }

    _BlockScalarChomp chomp = _BlockScalarChomp.clip;
    int? indentOffset;
    final String indicators = text.substring(1).trim();
    for (int index = 0; index < indicators.length; index += 1) {
      final String char = indicators[index];
      if (char == '-') {
        chomp = _BlockScalarChomp.strip;
        continue;
      }
      if (char == '+') {
        chomp = _BlockScalarChomp.keep;
        continue;
      }
      final int? parsedIndent = int.tryParse(char);
      if (parsedIndent != null) {
        indentOffset = parsedIndent;
        continue;
      }
      break;
    }

    return _BlockScalarHeader(
      folded: folded,
      chomp: chomp,
      indentOffset: indentOffset,
    );
  }

  _ParseResult _parseBlockScalar(
    List<_YamlLine> lines,
    int index,
    int parentIndent,
    _BlockScalarHeader header,
  ) {
    final List<String> scalarLines = <String>[];
    int cursor = index;
    int? contentIndent = header.indentOffset == null
        ? null
        : parentIndent + header.indentOffset!;

    while (cursor < lines.length) {
      final _YamlLine line = lines[cursor];
      if (!line.isBlank && line.indent <= parentIndent) {
        break;
      }
      if (line.isBlank) {
        scalarLines.add('');
        cursor += 1;
        continue;
      }

      contentIndent ??= line.indent;
      if (line.indent < contentIndent) {
        break;
      }

      if (line.raw.length <= contentIndent) {
        scalarLines.add('');
      } else {
        scalarLines.add(line.raw.substring(contentIndent));
      }
      cursor += 1;
    }

    final String body = header.folded
        ? _foldScalarLines(scalarLines)
        : scalarLines.join('\n');
    final String withTerminalNewline = scalarLines.isEmpty ? '' : '$body\n';
    final String normalized = _applyBlockScalarChomp(
      withTerminalNewline,
      header.chomp,
    );
    return _ParseResult(normalized, cursor);
  }

  String _foldScalarLines(List<String> lines) {
    if (lines.isEmpty) {
      return '';
    }
    final StringBuffer buffer = StringBuffer();
    for (int index = 0; index < lines.length; index += 1) {
      final String line = lines[index];
      buffer.write(line);
      if (index == lines.length - 1) {
        continue;
      }
      final String next = lines[index + 1];
      if (line.isEmpty || next.isEmpty) {
        buffer.write('\n');
      } else {
        buffer.write(' ');
      }
    }
    return buffer.toString();
  }

  String _applyBlockScalarChomp(String value, _BlockScalarChomp chomp) {
    return switch (chomp) {
      _BlockScalarChomp.keep => value,
      _BlockScalarChomp.strip => value.replaceFirst(RegExp(r'\n+$'), ''),
      _BlockScalarChomp.clip =>
        !value.endsWith('\n')
            ? value
            : '${value.replaceFirst(RegExp(r'\n+$'), '')}\n',
    };
  }

  Object? _parseScalar(String text) {
    if (text == 'null' || text == '~') {
      return null;
    }
    if (text == 'true') {
      return true;
    }
    if (text == 'false') {
      return false;
    }
    if (RegExp(r'^-?\d+$').hasMatch(text)) {
      return int.parse(text);
    }
    if (RegExp(r'^-?\d+\.\d+$').hasMatch(text)) {
      return double.parse(text);
    }
    if (text.length >= 2 &&
        ((text.startsWith('"') && text.endsWith('"')) ||
            (text.startsWith("'") && text.endsWith("'")))) {
      return text.substring(1, text.length - 1);
    }
    return text;
  }
}

class _YamlLine {
  _YamlLine({
    required this.indent,
    required this.text,
    required this.raw,
    required this.isBlank,
    required this.isComment,
  });

  final int indent;
  final String text;
  final String raw;
  final bool isBlank;
  final bool isComment;
}

enum _BlockScalarChomp { clip, strip, keep }

class _BlockScalarHeader {
  _BlockScalarHeader({
    required this.folded,
    required this.chomp,
    required this.indentOffset,
  });

  final bool folded;
  final _BlockScalarChomp chomp;
  final int? indentOffset;
}

class _ParseResult {
  _ParseResult(this.value, this.nextIndex);

  final Object? value;
  final int nextIndex;
}
