import 'package:adk/adk.dart';
import 'package:test/test.dart';

void main() {
  group('CLI schemaExpectsText uppercase & list-typed union parity', () {
    test('handles uppercase STRING, [STRING, NULL], and list-typed anyOf/oneOf', () {
      expect(schemaExpectsText(<String, Object?>{'type': 'STRING'}), isTrue);
      expect(
        schemaExpectsText(<String, Object?>{
          'type': <String>['STRING', 'NULL'],
        }),
        isTrue,
      );
      expect(
        schemaExpectsText(<String, Object?>{
          'anyOf': <Object?>[
            <String, Object?>{
              'type': <String>['STRING', 'NULL'],
            },
            <String, Object?>{'type': 'NULL'},
          ],
        }),
        isTrue,
      );
      expect(
        schemaExpectsText(<String, Object?>{
          'oneOf': <Object?>[
            <String, Object?>{'type': 'STRING'},
            <String, Object?>{'type': 'INTEGER'},
          ],
        }),
        isFalse,
      );
    });
  });
}
