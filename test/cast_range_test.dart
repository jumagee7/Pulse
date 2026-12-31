import 'package:flutter_test/flutter_test.dart';
import 'package:pulse/services/cast_service.dart';

void main() {
  group('Cast media byte ranges', () {
    test('parses standard and suffix byte ranges', () {
      expect(parseByteRange(null, 100), (0, 99));
      expect(parseByteRange('bytes=10-', 100), (10, 99));
      expect(parseByteRange('bytes=10-500', 100), (10, 99));
      expect(parseByteRange('bytes=-20', 100), (80, 99));
      expect(parseByteRange('bytes=-200', 100), (0, 99));
      expect(parseByteRange('bytes=100-', 100), isNull);
      expect(parseByteRange('bytes=20-10', 100), isNull);
      expect(parseByteRange('bytes=-0', 100), isNull);
      expect(parseByteRange('bytes=0-1,4-5', 100), isNull);
      expect(parseByteRange(null, 0), isNull);
    });
  });

  group('Cast queue ordering', () {
    test('preserves normal queue order when shuffle is disabled', () {
      expect(
        buildCastQueueOrder(4, 2, shuffleEnabled: false),
        [0, 1, 2, 3],
      );
    });

    test('rotates the current item to the front of shuffle order', () {
      expect(
        buildCastQueueOrder(
          5,
          3,
          shuffleEnabled: true,
          shuffleIndices: [2, 3, 0, 4, 1],
        ),
        [3, 0, 4, 1, 2],
      );
    });

    test('removes invalid and duplicate shuffle indices and fills omissions', () {
      final order = buildCastQueueOrder(
        4,
        2,
        shuffleEnabled: true,
        shuffleIndices: [9, 1, 1, -1],
      );
      expect(order.first, 2);
      expect(order.toSet(), {0, 1, 2, 3});
      expect(order.length, 4);
    });

    test('rejects invalid queue bounds', () {
      expect(
        () => buildCastQueueOrder(0, 0, shuffleEnabled: false),
        throwsArgumentError,
      );
      expect(
        () => buildCastQueueOrder(3, 3, shuffleEnabled: true),
        throwsArgumentError,
      );
    });
  });
}
