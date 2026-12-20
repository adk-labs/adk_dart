import 'package:adk/src/cli/service_registry.dart';
import 'package:adk_dart/src/memory/mongodb_memory_service.dart';
import 'package:adk_dart/src/sessions/mongodb_session_service.dart';
import 'package:test/test.dart';

void main() {
  setUp(resetServiceRegistryForTest);
  tearDown(resetServiceRegistryForTest);

  group('ServiceRegistry MongoDB schemes', () {
    test('registers mongodb:// and mongodb+srv:// session services', () async {
      final ServiceRegistry registry = getServiceRegistry();

      final Object? standard = registry.createSessionService(
        'mongodb://localhost:27017/custom_sessions',
      );
      expect(standard, isA<MongoDbSessionService>());
      final MongoDbSessionService standardService =
          standard! as MongoDbSessionService;
      expect(standardService.databaseName, 'custom_sessions');
      await standardService.close();

      final Object? srv = registry.createSessionService(
        'mongodb+srv://user:pass@cluster.example.mongodb.net/?retryWrites=true',
      );
      expect(srv, isA<MongoDbSessionService>());
      final MongoDbSessionService srvService = srv! as MongoDbSessionService;
      expect(srvService.databaseName, 'adk_sessions');
      await srvService.close();

      final Object? replicaSet = registry.createSessionService(
        'mongodb://h1:27017,h2:27017/?replicaSet=rs0',
        kwargs: <String, Object?>{'database_name': 'rs_sessions'},
      );
      expect(replicaSet, isA<MongoDbSessionService>());
      final MongoDbSessionService rsService =
          replicaSet! as MongoDbSessionService;
      expect(rsService.databaseName, 'rs_sessions');
      await rsService.close();
    });

    test('registers mongodb:// and mongodb+srv:// memory services', () async {
      final ServiceRegistry registry = getServiceRegistry();

      final Object? standard = registry.createMemoryService(
        'mongodb://localhost:27017/custom_memories',
      );
      expect(standard, isA<MongoDbMemoryService>());
      final MongoDbMemoryService standardService =
          standard! as MongoDbMemoryService;
      expect(standardService.databaseName, 'custom_memories');
      await standardService.close();

      final Object? srv = registry.createMemoryService(
        'mongodb+srv://user:pass@cluster.example.mongodb.net/?w=majority',
      );
      expect(srv, isA<MongoDbMemoryService>());
      final MongoDbMemoryService srvService = srv! as MongoDbMemoryService;
      expect(srvService.databaseName, 'adk_memories');
      await srvService.close();

      final Object? replicaSet = registry.createMemoryService(
        'mongodb://h1:27017,h2:27017/?replicaSet=rs0',
        kwargs: <String, Object?>{'database_name': 'rs_memories'},
      );
      expect(replicaSet, isA<MongoDbMemoryService>());
      final MongoDbMemoryService rsService =
          replicaSet! as MongoDbMemoryService;
      expect(rsService.databaseName, 'rs_memories');
      await rsService.close();
    });
  });
}
