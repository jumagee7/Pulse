import 'package:flutter_test/flutter_test.dart';
import 'package:pulse/services/cast_service.dart';

void main() {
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
}
