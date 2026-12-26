import 'package:flutter_test/flutter_test.dart';
import 'package:pulse/services/youtube_title_parser.dart';

void main() {
  group('YoutubeTitleParser', () {
    test('parses compact artist-song titles', () {
      final result = YoutubeTitleParser.parse('Colloblue-Ukininginia');
      expect(result.artist, 'Colloblue');
      expect(result.title, 'Ukininginia');
    });

    test('parses spaced hyphen and removes official video suffix', () {
      final result = YoutubeTitleParser.parse(
        'Sauti Sol - Suzanna (Official Video)',
      );
      expect(result.artist, 'Sauti Sol');
      expect(result.title, 'Suzanna');
    });

    test('parses en dash and em dash separators', () {
      expect(
        YoutubeTitleParser.parse('Artist – Song').artist,
        'Artist',
      );
      expect(
        YoutubeTitleParser.parse('Artist — Song').title,
        'Song',
      );
    });

    test('parses YouTube Art Track middle-dot convention', () {
      final result = YoutubeTitleParser.parse('Title · Meghan Trainor');
      expect(result.title, 'Title');
      expect(result.artist, 'Meghan Trainor');
    });

    test('preserves featured performer information in the artist field', () {
      final result = YoutubeTitleParser.parse('Artist ft. Guest - Song');
      expect(result.artist, 'Artist ft. Guest');
      expect(result.title, 'Song');
    });

    test('does not invent an artist when no separator exists', () {
      final result = YoutubeTitleParser.parse('Ukininginia (Official Audio)');
      expect(result.artist, isNull);
      expect(result.title, 'Ukininginia');
    });

    test('does not remove meaningful parentheses', () {
      final result = YoutubeTitleParser.parse('Artist - Song (Part II)');
      expect(result.artist, 'Artist');
      expect(result.title, 'Song (Part II)');
    });

    test('removes unbracketed official suffixes', () {
      final result = YoutubeTitleParser.parse('Artist - Song - Official Audio');
      expect(result.artist, 'Artist');
      expect(result.title, 'Song');
    });
  });
}
