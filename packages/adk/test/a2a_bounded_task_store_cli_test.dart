import 'package:adk/src/cli/service_registry.dart';
import 'package:adk/src/cli/utils/service_factory.dart';
import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('CLI & Dev A2A bounded task store parity (a4929329c)', () {
    test('ServiceRegistry memory task store returns BoundedA2aTaskStore', () {
      final ServiceRegistry registry = getServiceRegistry();
      final A2aTaskStore? store = registry.createTaskStoreService('memory://');
      expect(store, isA<BoundedA2aTaskStore>());
    });

    test('createTaskStoreFromOptions defaults to BoundedA2aTaskStore', () {
      final A2aTaskStore defaultStore = createTaskStoreFromOptions();
      expect(defaultStore, isA<BoundedA2aTaskStore>());

      final A2aTaskStore memoryUriStore = createTaskStoreFromOptions(
        taskStoreUri: 'memory://',
      );
      expect(memoryUriStore, isA<BoundedA2aTaskStore>());

      expect(
        () => createTaskStoreFromOptions(taskStoreUri: 'unsupported://foo'),
        throwsArgumentError,
      );
    });
  });
}
