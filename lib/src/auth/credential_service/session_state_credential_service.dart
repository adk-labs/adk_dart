/// Session-state-backed credential persistence implementation.
library;

import '../../agents/callback_context.dart';
import '../auth_credential.dart';
import '../auth_resume.dart';
import '../auth_tool.dart';
import '../oauth2_credential_util.dart';
import 'base_credential_service.dart';

/// Stores credentials in callback context state.
class SessionStateCredentialService extends BaseCredentialService {
  /// Creates a session-state credential service.
  SessionStateCredentialService({this.statePrefix = ''});

  /// State key prefix for persisted credentials.
  final String statePrefix;

  /// Loads a credential copy for [authConfig], if present in state.
  @override
  Future<AuthCredential?> loadCredential(
    AuthConfig authConfig,
    CallbackContext callbackContext,
  ) async {
    if (authConfig.credentialKey.isEmpty) {
      return null;
    }
    final String key = '$statePrefix${authConfig.credentialKey}';
    final Object? raw = callbackContext.state[key];
    AuthCredential? stored;
    if (raw is AuthCredential) {
      stored = raw.copyWith();
    } else if (raw is Map) {
      stored = parseAuthCredentialPayload(raw);
    } else {
      return null;
    }
    if (stored == null) {
      return null;
    }
    return withConfiguredClientSecret(
      credential: stored,
      rawCredential: authConfig.rawAuthCredential,
    );
  }

  /// Saves a credential copy for [authConfig] into state.
  @override
  Future<void> saveCredential(
    AuthConfig authConfig,
    CallbackContext callbackContext,
  ) async {
    if (authConfig.credentialKey.isEmpty) {
      throw ArgumentError('credential_key is empty.');
    }
    final String key = '$statePrefix${authConfig.credentialKey}';
    final AuthCredential? exchanged = authConfig.exchangedAuthCredential;
    if (exchanged == null) {
      callbackContext.state[key] = null;
      return;
    }
    callbackContext.state[key] = credentialWithoutClientSecret(exchanged);
  }
}
