/// Extracts artist/title pairs from common YouTube music-title conventions.
///
/// Supported examples:
/// - Artist - Song
/// - Artist-Song (compact separator used by many regional uploads)
/// - Song · Artist (common on YouTube Art Tracks)
/// - Artist – Song / Artist — Song
///
/// This parser deliberately does not guess an artist when there is no
/// recognizable separator. Catalogue matching can then use the full title.
class YoutubeTitleParser {
  const YoutubeTitleParser._();

  static final RegExp _decorativeSuffix = RegExp(
    r'\s*[\[(](?:official\s+(?:music\s+)?video|official\s+audio|official\s+lyric(?:s)?\s+video|lyric(?:s)?\s+video|audio|video|visuali[sz]er|4k|hd|full\s+hd|live(?:\s+performance)?|remaster(?:ed)?|lyrics?)[\])]\s*$',
    caseSensitive: false,
  );

  static final RegExp _plainSuffix = RegExp(
    r'\s*[-|]\s*(?:official\s+(?:music\s+)?video|official\s+audio|official\s+lyric(?:s)?\s+video|lyric(?:s)?\s+video|audio|video|visuali[sz]er|4k|hd|full\s+hd|live(?:\s+performance)?|remaster(?:ed)?|lyrics?)\s*$',
    caseSensitive: false,
  );

  static ({String title, String? artist}) parse(String rawTitle) {
    var value = rawTitle
        .replaceAll('\u200b', '')
        .replaceAll('\uFEFF', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    // Remove only known promotional/format suffixes. Other parenthetical
    // content (including featured performers) is meaningful metadata.
    while (true) {
      final cleaned = value
          .replaceFirst(_decorativeSuffix, '')
          .replaceFirst(_plainSuffix, '')
          .trim();
      if (cleaned == value) break;
      value = cleaned;
    }

    if (value.isEmpty) return (title: rawTitle.trim(), artist: null);

    // YouTube Art Tracks commonly render "Song · Artist".
    final middleDot = value.lastIndexOf(' · ');
    if (middleDot > 0 && middleDot + 3 < value.length) {
      final title = value.substring(0, middleDot).trim();
      final artist = value.substring(middleDot + 3).trim();
      if (_plausible(title, artist)) {
        return (title: title, artist: artist);
      }
    }

    // Official-style music video titles generally use "Artist - Song".
    // Accept compact separators too (e.g. "Colloblue-Ukininginia").
    final separators = <RegExp>[
      RegExp(r'\s+[-–—]\s+'),
      RegExp(r'(?<=[A-Za-z0-9])[-–—](?=[A-Za-z0-9])'),
    ];
    for (final separator in separators) {
      final match = separator.firstMatch(value);
      if (match == null) continue;
      final artist = value.substring(0, match.start).trim();
      final title = value.substring(match.end).trim();
      if (_plausible(artist, title)) {
        return (title: title, artist: artist);
      }
    }

    return (title: value, artist: null);
  }

  static bool _plausible(String first, String second) {
    if (first.isEmpty || second.isEmpty) return false;
    if (first.length > 80 || first.length < 2) return false;
    if (second.length < 2) return false;
    // Avoid interpreting URLs or obvious upload metadata as an artist.
    final lower = first.toLowerCase();
    if (lower.startsWith('http') ||
        lower == 'provided to youtube by' ||
        lower == 'official video' ||
        lower == 'official audio') {
      return false;
    }
    return true;
  }
}
