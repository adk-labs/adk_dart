/// Google Cloud Agent Identity and IAM Connector authentication integration.
library;

export 'agent_identity_stub.dart'
    if (dart.library.io) 'agent_identity_io.dart';
