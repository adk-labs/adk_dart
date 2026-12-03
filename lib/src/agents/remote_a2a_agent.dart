/// Remote A2A agent client and configuration primitives.
library;

export 'remote_a2a_agent_stub.dart'
    if (dart.library.io) 'remote_a2a_agent_io.dart';
