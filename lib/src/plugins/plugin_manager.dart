/// Plugin hooks and implementations for ADK runtime pipelines.
library;

import '../agents/base_agent.dart';
import '../agents/callback_context.dart';
import '../agents/invocation_context.dart';
import '../events/event.dart';
import '../models/llm_request.dart';
import '../models/llm_response.dart';
import '../tools/base_tool.dart';
import '../tools/tool_context.dart';
import '../types/content.dart';
import 'base_plugin.dart';

/// Exception thrown for plugin manager callback/close failures.
class PluginManagerException implements Exception {
  /// Creates a plugin manager exception with [message].
  PluginManagerException(this.message, {this.cause, this.stackTrace});

  /// Error message describing the plugin manager failure.
  final String message;

  /// Underlying exception or error that triggered this failure, if any.
  final Object? cause;

  /// Stack trace captured when [cause] was thrown, if any.
  final StackTrace? stackTrace;

  @override
  String toString() => 'PluginManagerException: $message';
}

/// Coordinates plugin registration and callback dispatching.
class PluginManager {
  /// Creates a plugin manager with optional initial [plugins].
  PluginManager({List<BasePlugin>? plugins, Duration? closeTimeout})
    : _closeTimeout = closeTimeout ?? const Duration(seconds: 5),
      _plugins = <BasePlugin>[] {
    if (plugins != null) {
      for (final BasePlugin plugin in plugins) {
        registerPlugin(plugin);
      }
    }
  }

  final Duration _closeTimeout;
  final List<BasePlugin> _plugins;
  bool _skipClosingPlugins = false;

  /// Registered plugins in execution order.
  List<BasePlugin> get plugins => List<BasePlugin>.unmodifiable(_plugins);

  Future<T?> _runCallbacks<T>({
    required String callbackName,
    required Future<T?> Function(BasePlugin plugin) invoke,
    CallbackContext? callbackContext,
  }) async {
    final CallbackType? callbackType = CallbackType.fromValue(callbackName);
    for (final BasePlugin plugin in _plugins) {
      try {
        final T? result = callbackType == null
            ? await invoke(plugin)
            : await runWithCallbackScope<T?>(
                CallbackInfo(
                  type: callbackType,
                  name: callbackName,
                  pluginName: plugin.name,
                ),
                () => invoke(plugin),
                callbackContext: callbackContext,
              );
        if (result != null) {
          return result;
        }
      } catch (error, stackTrace) {
        throw PluginManagerException(
          "Error in plugin '${plugin.name}' during "
          "'$callbackName' callback: $error",
          cause: error,
          stackTrace: stackTrace,
        );
      }
    }
    return null;
  }

  /// Registers [plugin].
  ///
  /// Throws an [ArgumentError] if another plugin has the same name.
  void registerPlugin(BasePlugin plugin) {
    if (_plugins.any((BasePlugin item) => item.name == plugin.name)) {
      throw ArgumentError(
        'Plugin with name `${plugin.name}` already registered.',
      );
    }
    _plugins.add(plugin);
  }

  /// Returns the plugin registered as [pluginName], if present.
  BasePlugin? getPlugin(String pluginName) {
    for (final BasePlugin plugin in _plugins) {
      if (plugin.name == pluginName) {
        return plugin;
      }
    }
    return null;
  }

  /// Controls whether [close] tears down registered plugin instances.
  ///
  /// Set this when the manager references plugins owned by another runner.
  void setSkipClosingPlugins(bool value) {
    _skipClosingPlugins = value;
  }

  /// Runs the `onUserMessageCallback` chain.
  Future<Content?> runOnUserMessageCallback({
    required Content userMessage,
    required InvocationContext invocationContext,
  }) async {
    return _runCallbacks<Content>(
      callbackName: 'on_user_message_callback',
      invoke: (BasePlugin plugin) {
        return plugin.onUserMessageCallback(
          userMessage: userMessage,
          invocationContext: invocationContext,
        );
      },
    );
  }

  /// Runs the `beforeRunCallback` chain.
  Future<Content?> runBeforeRunCallback({
    required InvocationContext invocationContext,
  }) async {
    return _runCallbacks<Content>(
      callbackName: 'before_run_callback',
      invoke: (BasePlugin plugin) {
        return plugin.beforeRunCallback(invocationContext: invocationContext);
      },
    );
  }

  /// Runs all `afterRunCallback` hooks.
  Future<void> runAfterRunCallback({
    required InvocationContext invocationContext,
  }) async {
    for (final BasePlugin plugin in _plugins) {
      try {
        await runWithCallbackScope<void>(
          CallbackInfo(
            type: CallbackType.afterRun,
            name: CallbackType.afterRun.value,
            pluginName: plugin.name,
          ),
          () => plugin.afterRunCallback(invocationContext: invocationContext),
        );
      } catch (error) {
        throw PluginManagerException(
          "Error in plugin '${plugin.name}' during "
          "'after_run_callback' callback: $error",
        );
      }
    }
  }

  /// Runs the `onEventCallback` chain.
  Future<Event?> runOnEventCallback({
    required InvocationContext invocationContext,
    required Event event,
  }) async {
    return _runCallbacks<Event>(
      callbackName: 'on_event_callback',
      invoke: (BasePlugin plugin) {
        return plugin.onEventCallback(
          invocationContext: invocationContext,
          event: event,
        );
      },
    );
  }

  /// Runs the `beforeAgentCallback` chain.
  Future<Content?> runBeforeAgentCallback({
    required BaseAgent agent,
    required CallbackContext callbackContext,
  }) async {
    return _runCallbacks<Content>(
      callbackName: 'before_agent_callback',
      callbackContext: callbackContext,
      invoke: (BasePlugin plugin) {
        return plugin.beforeAgentCallback(
          agent: agent,
          callbackContext: callbackContext,
        );
      },
    );
  }

  /// Runs the `afterAgentCallback` chain.
  Future<Content?> runAfterAgentCallback({
    required BaseAgent agent,
    required CallbackContext callbackContext,
  }) async {
    return _runCallbacks<Content>(
      callbackName: 'after_agent_callback',
      callbackContext: callbackContext,
      invoke: (BasePlugin plugin) {
        return plugin.afterAgentCallback(
          agent: agent,
          callbackContext: callbackContext,
        );
      },
    );
  }

  /// Runs the `beforeModelCallback` chain.
  Future<LlmResponse?> runBeforeModelCallback({
    required CallbackContext callbackContext,
    required LlmRequest llmRequest,
  }) async {
    return _runCallbacks<LlmResponse>(
      callbackName: 'before_model_callback',
      callbackContext: callbackContext,
      invoke: (BasePlugin plugin) {
        return plugin.beforeModelCallback(
          callbackContext: callbackContext,
          llmRequest: llmRequest,
        );
      },
    );
  }

  /// Runs the `afterModelCallback` chain.
  Future<LlmResponse?> runAfterModelCallback({
    required CallbackContext callbackContext,
    required LlmResponse llmResponse,
  }) async {
    return _runCallbacks<LlmResponse>(
      callbackName: 'after_model_callback',
      callbackContext: callbackContext,
      invoke: (BasePlugin plugin) {
        return plugin.afterModelCallback(
          callbackContext: callbackContext,
          llmResponse: llmResponse,
        );
      },
    );
  }

  /// Runs the `onModelErrorCallback` chain.
  Future<LlmResponse?> runOnModelErrorCallback({
    required CallbackContext callbackContext,
    required LlmRequest llmRequest,
    required Exception error,
  }) async {
    return _runCallbacks<LlmResponse>(
      callbackName: 'on_model_error_callback',
      callbackContext: callbackContext,
      invoke: (BasePlugin plugin) {
        return plugin.onModelErrorCallback(
          callbackContext: callbackContext,
          llmRequest: llmRequest,
          error: error,
        );
      },
    );
  }

  /// Runs the `beforeToolCallback` chain.
  Future<Map<String, dynamic>?> runBeforeToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
  }) async {
    return _runCallbacks<Map<String, dynamic>>(
      callbackName: 'before_tool_callback',
      callbackContext: toolContext,
      invoke: (BasePlugin plugin) {
        return plugin.beforeToolCallback(
          tool: tool,
          toolArgs: toolArgs,
          toolContext: toolContext,
        );
      },
    );
  }

  /// Runs the `afterToolCallback` chain.
  Future<Map<String, dynamic>?> runAfterToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
    required Map<String, dynamic> result,
  }) async {
    return _runCallbacks<Map<String, dynamic>>(
      callbackName: 'after_tool_callback',
      callbackContext: toolContext,
      invoke: (BasePlugin plugin) {
        return plugin.afterToolCallback(
          tool: tool,
          toolArgs: toolArgs,
          toolContext: toolContext,
          result: result,
        );
      },
    );
  }

  /// Runs the `onToolErrorCallback` chain.
  Future<Map<String, dynamic>?> runOnToolErrorCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
    required Exception error,
  }) async {
    return _runCallbacks<Map<String, dynamic>>(
      callbackName: 'on_tool_error_callback',
      callbackContext: toolContext,
      invoke: (BasePlugin plugin) {
        return plugin.onToolErrorCallback(
          tool: tool,
          toolArgs: toolArgs,
          toolContext: toolContext,
          error: error,
        );
      },
    );
  }

  /// Runs the `onAgentErrorCallback` for all plugins.
  Future<void> runOnAgentErrorCallback({
    required BaseAgent agent,
    required CallbackContext callbackContext,
    required Object error,
  }) async {
    await _runNotificationCallbacks(
      'on_agent_error_callback',
      (BasePlugin plugin) => plugin.onAgentErrorCallback(
        agent: agent,
        callbackContext: callbackContext,
        error: error,
      ),
      callbackContext: callbackContext,
    );
  }

  /// Runs the `onRunErrorCallback` for all plugins.
  Future<void> runOnRunErrorCallback({
    required InvocationContext invocationContext,
    required Object error,
  }) async {
    await _runNotificationCallbacks(
      'on_run_error_callback',
      (BasePlugin plugin) => plugin.onRunErrorCallback(
        invocationContext: invocationContext,
        error: error,
      ),
    );
  }

  /// Executes a notification-only callback for all registered plugins.
  ///
  /// Unlike [_runCallbacks], this method is best-effort: it always iterates
  /// all plugins regardless of return values or exceptions. If a plugin's
  /// callback raises, the error is swallowed and iteration continues so that
  /// every plugin gets notified.
  Future<void> _runNotificationCallbacks(
    String callbackName,
    Future<void> Function(BasePlugin plugin) invoke, {
    CallbackContext? callbackContext,
  }) async {
    final CallbackType? callbackType = CallbackType.fromValue(callbackName);
    for (final BasePlugin plugin in _plugins) {
      try {
        if (callbackType == null) {
          await invoke(plugin);
        } else {
          await runWithCallbackScope<void>(
            CallbackInfo(
              type: callbackType,
              name: callbackName,
              pluginName: plugin.name,
            ),
            () => invoke(plugin),
            callbackContext: callbackContext,
          );
        }
      } catch (_) {
        // Best-effort: a failure in a notification callback must never mask
        // the original error, so log-and-continue (suppress here).
      }
    }
  }

  /// Closes all plugins and reports aggregated close failures.
  Future<void> close() async {
    if (_skipClosingPlugins) {
      return;
    }

    final Map<String, Object> errors = <String, Object>{};
    for (final BasePlugin plugin in _plugins) {
      try {
        await plugin.close().timeout(_closeTimeout);
      } catch (error) {
        errors[plugin.name] = error;
      }
    }

    if (errors.isNotEmpty) {
      final String summary = errors.entries
          .map((MapEntry<String, Object> entry) {
            return "'${entry.key}': ${entry.value.runtimeType}";
          })
          .join(', ');
      throw PluginManagerException('Failed to close plugins: $summary');
    }
  }
}
