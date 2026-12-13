import 'package:flutter_test/flutter_test.dart';
import 'package:pulse/services/music_handler.dart';

void main() {
  test(
    'Play Next shuffle order puts the inserted item after the current one',
    () {
      final order = playNextShuffleIndices(
        effectiveIndices: [2, 0, 1],
        currentIndex: 0,
        insertionIndex: 1,
      );

      expect(order, [3, 0, 1, 2]);
    },
  );

  test(
    'Play Next repositions an already queued item without losing shuffle order',
    () {
      final order = playNextShuffleIndices(
        effectiveIndices: [2, 0, 3, 1],
        currentIndex: 0,
        insertionIndex: 1,
        removedIndex: 3,
      );

      expect(order, [3, 0, 1, 2]);
    },
  );
}
