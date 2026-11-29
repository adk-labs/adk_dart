/// Authenticated wrapper for function-based tools.
library;

import '../auth/auth_credential.dart';
import '../models/llm_request.dart';
import 'base_authenticated_tool.dart';
import 'function_tool.dart';
import 'tool_context.dart';

/// Authenticated tool wrapper around a function tool delegate.
class AuthenticatedFunctionTool extends BaseAuthenticatedTool {
  /// Creates an authenticated wrapper around a function tool delegate.
  AuthenticatedFunctionTool({
    required Function func,
    required super.name,
    super.description = '',
    super.authConfig,
    super.responseForAuthRequired,
    Object requireConfirmation = false,
  }) : _delegate = FunctionTool(
         func: func,
         name: name,
         description: description,
         requireConfirmation: requireConfirmation,
       );

  final FunctionTool _delegate;

  @override
  FunctionDeclaration? getDeclaration() {
    return _delegate.getDeclaration();
  }

  @override
  Future<Object?> runAuthenticated({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
    required AuthCredential? credential,
  }) async {
    final Map<String, dynamic> argsToCall = Map<String, dynamic>.of(args);
    if (_acceptsCredentialParameter(_delegate.func)) {
      argsToCall['credential'] = credential;
    }
    return _delegate.run(args: argsToCall, toolContext: toolContext);
  }
}

bool _acceptsCredentialParameter(Function func) {
  final String sig = func.runtimeType.toString();
  final int arrowIndex = sig.indexOf('=>');
  final String paramsPart = arrowIndex >= 0
      ? sig.substring(0, arrowIndex)
      : sig;
  return RegExp(r'\bcredential\b').hasMatch(paramsPart);
}
