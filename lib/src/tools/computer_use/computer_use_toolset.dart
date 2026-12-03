// ignore_for_file: non_constant_identifier_names

/// Toolset that adapts base computer interfaces into ADK tools.
library;

import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;

import '../../agents/readonly_context.dart';
import '../../models/llm_request.dart';
import '../../utils/model_name_utils.dart';
import '../base_tool.dart';
import '../base_toolset.dart';
import '../tool_context.dart';
import '_url_guard.dart';
import 'base_computer.dart';
import 'computer_use_tool.dart';

/// Base-computer methods that are intentionally excluded from tool adaptation.
const Set<String> excludedComputerMethods = <String>{
  'screen_size',
  'environment',
  'close',
  'prepare',
};

const Map<String, List<String>> _legacyToModernMap = <String, List<String>>{
  'click_at': <String>['click'],
  'hover_at': <String>['move'],
  'type_text_at': <String>['type'],
  'scroll_at': <String>['scroll'],
  'scroll_document': <String>['scroll'],
  'current_state': <String>['take_screenshot'],
  'key_combination': <String>['press_key', 'hotkey'],
};

const Map<String, List<String>> _modernToLegacyMap = <String, List<String>>{
  'click': <String>['click_at'],
  'move': <String>['hover_at'],
  'type': <String>['type_text_at'],
  'scroll': <String>['scroll_at', 'scroll_document'],
  'take_screenshot': <String>['current_state'],
  'press_key': <String>['key_combination'],
  'hotkey': <String>['key_combination'],
};

Set<String> _expandLocalExclusions(Iterable<String> excludedNames) {
  final Set<String> expanded = <String>{...excludedNames};
  for (final String name in List<String>.from(expanded)) {
    if (name == 'scroll') {
      expanded.add('scroll_at');
      continue;
    }
    if (name == 'press_key' || name == 'hotkey') {
      continue;
    }
    expanded.addAll(_legacyToModernMap[name] ?? const <String>[]);
    expanded.addAll(_modernToLegacyMap[name] ?? const <String>[]);
  }
  if (expanded.contains('wait_5_seconds')) {
    expanded.add('wait');
  }
  if (expanded.contains('wait')) {
    expanded.add('wait_5_seconds');
  }
  if (expanded.contains('type') ||
      expanded.contains('type_text_at') ||
      expanded.contains('type_text')) {
    expanded.addAll(const <String>['type', 'type_text_at', 'type_text']);
  }
  if (expanded.contains('press_key') && expanded.contains('hotkey')) {
    expanded.add('key_combination');
  }
  return expanded;
}

bool _isModernGeminiModel(String? modelName) {
  return isGemini3OrNewer(modelName);
}

Future<bool> _isSafeUrl(String url, {bool allowPrivateNetwork = false}) =>
    isSafeComputerUseUrl(url, allowPrivateNetwork: allowPrivateNetwork);

(int?, int?) _resolveCoordinates(int? x, int? y, List<Object?>? coordinate) {
  if (coordinate != null &&
      coordinate.length == 2 &&
      coordinate[0] is num &&
      coordinate[1] is num) {
    return ((coordinate[0] as num).toInt(), (coordinate[1] as num).toInt());
  }
  return (x, y);
}

/// Adapter output used to replace generated computer-use tools.
class ComputerUseToolAdapter {
  /// Creates a computer-use tool adapter output.
  ComputerUseToolAdapter({required this.name, required this.func});

  /// Replacement tool name.
  final String name;

  /// Replacement tool function.
  final Function func;
}

/// Toolset that surfaces [BaseComputer] actions as ADK tools.
class ComputerUseToolset extends BaseToolset {
  /// Creates a computer-use toolset for [computer].
  ComputerUseToolset({
    required BaseComputer computer,
    List<String>? excludedPredefinedFunctions,
    this.allowPrivateNetworkAccess = false,
    super.toolFilter,
    super.toolNamePrefix,
    super.disableInvocationCache,
  }) : _computer = computer,
       _excludedPredefinedFunctions = <String>{...?excludedPredefinedFunctions};

  final BaseComputer _computer;
  final Set<String> _excludedPredefinedFunctions;

  /// Whether navigation to private, loopback, or link-local URLs is allowed.
  final bool allowPrivateNetworkAccess;

  /// Underlying [BaseComputer] instance managed by this toolset.
  BaseComputer get computer => _computer;

  bool _initialized = false;
  bool _closed = false;
  List<ComputerUseTool>? _tools;
  Future<void> _lock = Future<void>.value();
  Future<void> _execLock = Future<void>.value();

  Future<T> _withLock<T>(Future<T> Function() action) async {
    final Completer<void> next = Completer<void>();
    final Future<void> previous = _lock;
    _lock = next.future;
    try {
      await previous;
      return await action();
    } finally {
      next.complete();
    }
  }

  Future<T> _withExecLock<T>(Future<T> Function() action) async {
    final Completer<void> next = Completer<void>();
    final Future<void> previous = _execLock;
    _execLock = next.future;
    try {
      await previous;
      return await action();
    } finally {
      next.complete();
    }
  }

  Future<Object?> _executeSerialized(
    ToolContext toolContext,
    Future<Object?> Function() action,
  ) {
    return _withExecLock<Object?>(() async {
      await _computer.prepare(toolContext);
      return action();
    });
  }

  Future<void> _ensureInitializedUnlocked() async {
    if (_initialized) {
      return;
    }
    await _computer.initialize();
    _initialized = true;
    _closed = false;
  }

  /// Adapts one generated computer-use tool in [llmRequest].
  static Future<void> adaptComputerUseTool({
    required String methodName,
    required FutureOr<Object> Function(Function original) adapterFunc,
    required LlmRequest llmRequest,
  }) async {
    if (excludedComputerMethods.contains(methodName)) {
      developer.log(
        'Method $methodName is not a valid BaseComputer method.',
        name: 'adk_dart.computer_use',
      );
      return;
    }

    final BaseTool? rawTool = llmRequest.toolsDict[methodName];
    if (rawTool is! ComputerUseTool) {
      developer.log(
        'Method $methodName not found in toolsDict as ComputerUseTool.',
        name: 'adk_dart.computer_use',
      );
      return;
    }

    final Object adapted = await Future<Object>.value(
      adapterFunc(rawTool.func),
    );
    late final String newMethodName;
    late final Function adaptedFunc;

    if (adapted is ComputerUseToolAdapter) {
      newMethodName = adapted.name;
      adaptedFunc = adapted.func;
    } else if (adapted is Function) {
      newMethodName = methodName;
      adaptedFunc = adapted;
    } else {
      developer.log(
        'Adapter result for $methodName must be Function or ComputerUseToolAdapter.',
        name: 'adk_dart.computer_use',
      );
      return;
    }

    final ComputerUseTool adaptedTool = ComputerUseTool(
      name: newMethodName,
      func: adaptedFunc,
      screenSize: rawTool.screenSize,
      virtualScreenSize: rawTool.virtualScreenSize,
      executor: rawTool.executor,
    );
    llmRequest.toolsDict[newMethodName] = adaptedTool;
    if (newMethodName != methodName) {
      llmRequest.toolsDict.remove(methodName);
    }
  }

  /// Returns generated computer-use tools, initializing lazily.
  @override
  Future<List<ComputerUseTool>> getTools({
    ReadonlyContext? readonlyContext,
  }) async {
    return _withLock<List<ComputerUseTool>>(() async {
      if (_tools != null) {
        if (toolFilter == null) {
          return _tools!;
        }
        return _tools!
            .where(
              (ComputerUseTool tool) => isToolSelected(tool, readonlyContext),
            )
            .toList(growable: false);
      }

      await _ensureInitializedUnlocked();
      final (int, int) screenSize = await _computer.screenSize();

      final List<ComputerUseTool> allTools = <ComputerUseTool>[
                ComputerUseTool(
                  name: 'open_web_browser',
                  func: () => _computer.openWebBrowser(),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'click_at',
                  func: ({required int x, required int y}) =>
                      _computer.clickAt(x, y),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'hover_at',
                  func: ({required int x, required int y}) =>
                      _computer.hoverAt(x, y),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'type_text_at',
                  func:
                      ({
                        required int x,
                        required int y,
                        required String text,
                        bool press_enter = true,
                        bool clear_before_typing = true,
                      }) => _computer.typeTextAt(
                        x,
                        y,
                        text,
                        pressEnter: press_enter,
                        clearBeforeTyping: clear_before_typing,
                      ),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'type_text',
                  func: ({required String text, bool press_enter = false}) =>
                      _computer.typeText(text, pressEnter: press_enter),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'scroll_document',
                  func: ({required String direction}) =>
                      _computer.scrollDocument(direction),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'scroll_at',
                  func:
                      ({
                        required int x,
                        required int y,
                        required String direction,
                        required int magnitude,
                      }) => _computer.scrollAt(x, y, direction, magnitude),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'wait',
                  func: ({num seconds = 1}) =>
                      _computer.wait(math.max(0, seconds.ceil())),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'go_back',
                  func: () => _computer.goBack(),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'go_forward',
                  func: () => _computer.goForward(),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'search',
                  func: () => _computer.search(),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'navigate',
                  func: ({required String url}) async {
                    final bool safe = await _isSafeUrl(
                      url,
                      allowPrivateNetwork: allowPrivateNetworkAccess,
                    );
                    if (!safe) {
                      developer.log(
                        'Blocked navigation to disallowed URL: $url',
                        name: 'adk_dart.computer_use',
                      );
                      final ComputerState state = await _computer
                          .currentState();
                      return <String, Object?>{
                        'error':
                            'Navigation to private or internal network URL is not allowed.',
                        'url': state.url,
                      };
                    }
                    return _computer.navigate(url);
                  },
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'key_combination',
                  func: ({required List<Object?> keys}) {
                    final List<String> normalized = keys
                        .map((Object? value) => '$value')
                        .toList(growable: false);
                    return _computer.keyCombination(normalized);
                  },
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'drag_and_drop',
                  func:
                      ({
                        required int x,
                        required int y,
                        required int destination_x,
                        required int destination_y,
                      }) => _computer.dragAndDrop(
                        x,
                        y,
                        destination_x,
                        destination_y,
                      ),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'current_state',
                  func: () => _computer.currentState(),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                // Modern (Gemini 3.x) action tools.
                ComputerUseTool(
                  name: 'click',
                  func:
                      ({
                        int? x,
                        int? y,
                        List<Object?>? coordinate,
                        String button = 'left',
                        int count = 1,
                      }) {
                        final (int? rx, int? ry) = _resolveCoordinates(
                          x,
                          y,
                          coordinate,
                        );
                        if (rx == null || ry == null) {
                          throw ArgumentError(
                            "Either ('x', 'y') or 'coordinate' must be provided for click",
                          );
                        }
                        return _computer.clickAt(rx, ry);
                      },
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'move',
                  func: ({int? x, int? y, List<Object?>? coordinate}) {
                    final (int? rx, int? ry) = _resolveCoordinates(
                      x,
                      y,
                      coordinate,
                    );
                    if (rx == null || ry == null) {
                      throw ArgumentError(
                        "Either ('x', 'y') or 'coordinate' must be provided for move",
                      );
                    }
                    return _computer.hoverAt(rx, ry);
                  },
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'type',
                  func:
                      ({
                        required String text,
                        int? x,
                        int? y,
                        List<Object?>? coordinate,
                        bool press_enter = false,
                        bool clear_before_typing = false,
                      }) {
                        final (int? rx, int? ry) = _resolveCoordinates(
                          x,
                          y,
                          coordinate,
                        );
                        if (rx != null && ry != null) {
                          return _computer.typeTextAt(
                            rx,
                            ry,
                            text,
                            pressEnter: press_enter,
                            clearBeforeTyping: clear_before_typing,
                          );
                        }
                        return _computer.typeText(
                          text,
                          pressEnter: press_enter,
                        );
                      },
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'scroll',
                  func:
                      ({
                        int? x,
                        int? y,
                        List<Object?>? coordinate,
                        String direction = 'down',
                        int magnitude_in_pixels = 300,
                        num? amount,
                      }) {
                        final (int? rx, int? ry) = _resolveCoordinates(
                          x,
                          y,
                          coordinate,
                        );
                        final int magnitude = amount != null
                            ? math.max(1, (amount * 100).toInt())
                            : magnitude_in_pixels;
                        if (rx != null && ry != null) {
                          return _computer.scrollAt(
                            rx,
                            ry,
                            direction,
                            magnitude,
                          );
                        }
                        return _computer.scrollDocument(direction);
                      },
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'take_screenshot',
                  func: () => _computer.currentState(),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'press_key',
                  func: ({required String key}) =>
                      _computer.keyCombination(<String>[key]),
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
                ComputerUseTool(
                  name: 'hotkey',
                  func: ({required List<Object?> keys}) {
                    final List<String> normalized = keys
                        .map((Object? value) => '$value')
                        .toList(growable: false);
                    return _computer.keyCombination(normalized);
                  },
                  screenSize: screenSize,
                  executor: _executeSerialized,
                ),
      ];
      final Set<String> expandedExclusions = _expandLocalExclusions(
        _excludedPredefinedFunctions,
      );
      _tools = allTools
          .where(
            (ComputerUseTool tool) => !expandedExclusions.contains(tool.name),
          )
          .toList(growable: false);

      if (toolFilter == null) {
        return _tools!;
      }
      return _tools!
          .where(
            (ComputerUseTool tool) => isToolSelected(tool, readonlyContext),
          )
          .toList(growable: false);
    });
  }

  /// Closes the underlying computer backend.
  @override
  Future<void> close() async {
    await _withLock<void>(() async {
      if (_closed) {
        return;
      }
      try {
        await _computer.close();
      } finally {
        _closed = true;
        _initialized = false;
        _tools = null;
      }
    });
  }

  /// Injects computer-use tools and environment metadata into [llmRequest].
  @override
  Future<void> processLlmRequest({
    required ToolContext toolContext,
    required LlmRequest llmRequest,
  }) async {
    final List<ComputerUseTool> tools = await getTools(
      readonlyContext: toolContext,
    );
    for (final ComputerUseTool tool in tools) {
      llmRequest.toolsDict[tool.name] = tool;
      await tool.processLlmRequest(
        toolContext: toolContext,
        llmRequest: llmRequest,
      );
    }

    final ComputerEnvironment environment = await _computer.environment();
    llmRequest.config.tools ??= <ToolDeclaration>[];
    if (!llmRequest.config.tools!.any(
      (ToolDeclaration tool) => tool.computerUse != null,
    )) {
      final bool isModern = _isModernGeminiModel(llmRequest.model);
      final Map<String, List<String>> mapping = isModern
          ? _legacyToModernMap
          : _modernToLegacyMap;
      final Set<String> mappedExclusions = <String>{};
      for (final String fn in _excludedPredefinedFunctions) {
        if (mapping.containsKey(fn)) {
          mappedExclusions.addAll(mapping[fn]!);
        } else {
          mappedExclusions.add(fn);
        }
      }

      llmRequest.config.tools!.add(
        ToolDeclaration(
          computerUse: <String, Object?>{
            'environment': _computerEnvironmentValue(environment),
            if (mappedExclusions.isNotEmpty)
              'excludedPredefinedFunctions': mappedExclusions.toList()..sort(),
          },
        ),
      );
    }
    llmRequest.config.labels['adk_computer_use_environment'] = environment.name;
  }
}

String _computerEnvironmentValue(ComputerEnvironment environment) {
  switch (environment) {
    case ComputerEnvironment.environmentBrowser:
      return 'ENVIRONMENT_BROWSER';
    case ComputerEnvironment.environmentUnspecified:
      return 'ENVIRONMENT_UNSPECIFIED';
  }
}
