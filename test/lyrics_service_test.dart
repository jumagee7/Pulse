import 'package:flutter_test/flutter_test.dart';
import 'package:pulse/services/lyrics_service.dart';

void main() {
  test('parses and sorts LRC timestamps with repeated chorus lines', () {
    final lines = LyricsService.parseSyncedLyrics(
      '[ar:Test Artist]\n'
      '[00:03.5]Later line\n'
      '[00:01.00][00:02.00]Repeated line\n'
      '[00:04.25]   \n',
    );

    expect(lines, hasLength(3));
    expect(lines[0].text, 'Repeated line');
    expect(lines[0].start, const Duration(seconds: 1));
    expect(lines[1].text, 'Repeated line');
    expect(lines[1].start, const Duration(seconds: 2));
    expect(lines[2].text, 'Later line');
    expect(lines[2].start, const Duration(seconds: 3, milliseconds: 500));
  });
}
