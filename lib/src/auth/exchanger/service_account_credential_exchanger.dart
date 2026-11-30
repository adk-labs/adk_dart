/// Shared utility and helper APIs for ADK runtime behavior.
library;

import '../../tools/_google_access_token.dart';
import '../auth_credential.dart';
import 'base_credential_exchanger.dart';

/// Callback signature for exchanging service-account credentials.
typedef ServiceAccountExchangeHandler =
    Future<AuthCredential?> Function(
      ServiceAccountAuth serviceAccount,
      String? authScheme,
    );

/// Optional exchanger hook for service-account based auth credentials.
class ServiceAccountCredentialExchanger extends BaseCredentialExchanger {
  /// Creates a service-account credential exchanger.
  ServiceAccountCredentialExchanger({this.exchangeHandler});

  /// Optional callback that performs the credential exchange.
  final ServiceAccountExchangeHandler? exchangeHandler;

  @override
  Future<ExchangeResult> exchange({
    required AuthCredential authCredential,
    String? authScheme,
  }) async {
    if (authCredential.authType != AuthCredentialType.serviceAccount) {
      return ExchangeResult(credential: authCredential, wasExchanged: false);
    }

    final ServiceAccountAuth? serviceAccount = authCredential.serviceAccount;
    if (serviceAccount == null) {
      return ExchangeResult(credential: authCredential, wasExchanged: false);
    }

    final ServiceAccountExchangeHandler handler =
        exchangeHandler ?? _defaultExchangeHandler;

    try {
      final AuthCredential? exchanged = await handler(
        serviceAccount,
        authScheme,
      );
      if (exchanged == null) {
        return ExchangeResult(credential: authCredential, wasExchanged: false);
      }
      return ExchangeResult(credential: exchanged, wasExchanged: true);
    } catch (_) {
      return ExchangeResult(credential: authCredential, wasExchanged: false);
    }
  }

  Future<AuthCredential?> _defaultExchangeHandler(
    ServiceAccountAuth serviceAccount,
    String? authScheme,
  ) async {
    if (!serviceAccount.useDefaultCredential) {
      return null;
    }
    final List<String> scopes =
        (serviceAccount.scopes == null || serviceAccount.scopes!.isEmpty)
        ? const <String>['https://www.googleapis.com/auth/cloud-platform']
        : serviceAccount.scopes!;
    final String token = await resolveDefaultGoogleAccessToken(scopes: scopes);
    if (token.isEmpty) {
      return null;
    }
    return AuthCredential(
      authType: AuthCredentialType.oauth2,
      oauth2: OAuth2Auth(accessToken: token),
    );
  }
}
