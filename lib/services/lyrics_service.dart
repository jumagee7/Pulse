import 'dart:async';
import 'dart:convert';
import 'dart:io';

class LyricLine {
  const LyricLine({required this.text, this.start});

  final String text;
  final Duration? start;
}

class TrackLyrics {
  const TrackLyrics({
    required this.lines,
    required this.source,
    this.isSynced = false,
    this.instrumental = false,
  });

  final List<LyricLine> lines;
  final String source;
  final bool isSynced;
  final bool instrumental;
}

class LyricsException implements Exception {
  const LyricsException(this.message);

  final String message;

  @override
  String toString() => message;
}

class LyricsRateLimitException extends LyricsException {
  const LyricsRateLimitException(super.message, this.retryAfter);

  final Duration? retryAfter;
}

class LyricsService {
  LyricsService({HttpClient? client})
    : _client = client ?? HttpClient()
        ..connectionTimeout = _requestTimeout;

  static const _requestTimeout = Duration(seconds: 12);
  static const _clientName = 'Pulse/1.0.0 (Android music player)';
  final HttpClient _client;
  final Map<String, Future<TrackLyrics?>> _cache = {};
  final Set<Future<TrackLyrics?>> _inFlight = {};
  DateTime? _retryUntil;
  bool _closeRequested = false;
  bool _closed = false;

  void close() {
    _closeRequested = true;
    _closeWhenIdle();
  }

  Future<TrackLyrics?> fetch({
    required String title,
    required String artist,
    String? album,
    Duration? duration,
  }) {
    final cleanTitle = title.trim();
    final cleanArtist = artist.trim();
    if (cleanTitle.isEmpty || cleanArtist.isEmpty) {
      throw ArgumentError('A track title and artist are required for lyrics.');
    }
    if (_closeRequested) {
      throw StateError('The lyrics service has been closed.');
    }
    final retryUntil = _retryUntil;
    if (retryUntil != null && retryUntil.isAfter(DateTime.now())) {
      throw LyricsRateLimitException(
        'A lyrics provider is temporarily rate-limiting requests.',
        retryUntil.difference(DateTime.now()),
      );
    }

    final key = [
      _normalize(cleanTitle),
      _normalize(cleanArtist),
      duration?.inSeconds ?? 0,
    ].join('|');
    return _cache.putIfAbsent(key, () {
      final request = _fetch(
        title: cleanTitle,
        artist: cleanArtist,
        album: album?.trim(),
        duration: duration,
      );
      _inFlight.add(request);
      request.then<void>(
        (_) {
          _inFlight.remove(request);
          _closeWhenIdle();
        },
        onError: (Object error, StackTrace stackTrace) {
          _cache.remove(key);
          _inFlight.remove(request);
          _closeWhenIdle();
        },
      );
      return request;
    });
  }

  void _closeWhenIdle() {
    if (_closeRequested && !_closed && _inFlight.isEmpty) {
      _closed = true;
      _client.close();
    }
  }

  void _respectRateLimit(LyricsRateLimitException error) {
    final retryAfter = error.retryAfter;
    if (retryAfter == null || retryAfter <= Duration.zero) return;
    final nextRetry = DateTime.now().add(retryAfter);
    if (_retryUntil == null || nextRetry.isAfter(_retryUntil!)) {
      _retryUntil = nextRetry;
    }
  }

  Future<TrackLyrics?> _fetch({
    required String title,
    required String artist,
    required String? album,
    required Duration? duration,
  }) async {
    final providerErrors = <String>[];
    LyricsRateLimitException? rateLimitError;
    try {
      final lyrics = await _fetchLrclibExact(
        title: title,
        artist: artist,
        album: album,
        duration: duration,
      );
      if (lyrics != null) return lyrics;
    } on LyricsRateLimitException catch (error) {
      rateLimitError = error;
      providerErrors.add('LRCLIB: ${error.message}');
    } on LyricsException catch (error) {
      providerErrors.add('LRCLIB: ${error.message}');
    } on IOException catch (error) {
      providerErrors.add('LRCLIB: $error');
    } on TimeoutException {
      providerErrors.add('LRCLIB timed out.');
    }

    if (rateLimitError == null) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      try {
        final lyrics = await _searchLrclib(title: title, artist: artist);
        if (lyrics != null) return lyrics;
      } on LyricsRateLimitException catch (error) {
        rateLimitError = error;
        providerErrors.add('LRCLIB search: ${error.message}');
      } on LyricsException catch (error) {
        providerErrors.add('LRCLIB search: ${error.message}');
      } on IOException catch (error) {
        providerErrors.add('LRCLIB search: $error');
      } on TimeoutException {
        providerErrors.add('LRCLIB search timed out.');
      }
    }

    try {
      final lyrics = await _fetchLyricsOvh(title: title, artist: artist);
      if (lyrics != null) return lyrics;
    } on LyricsRateLimitException catch (error) {
      rateLimitError ??= error;
      providerErrors.add('lyrics.ovh: ${error.message}');
    } on LyricsException catch (error) {
      providerErrors.add('lyrics.ovh: ${error.message}');
    } on IOException catch (error) {
      providerErrors.add('lyrics.ovh: $error');
    } on TimeoutException {
      providerErrors.add('lyrics.ovh timed out.');
    }

    if (rateLimitError != null) {
      _respectRateLimit(rateLimitError);
      throw rateLimitError;
    }
    if (providerErrors.isNotEmpty) {
      throw LyricsException(providerErrors.join('\n'));
    }
    return null;
  }

  Future<TrackLyrics?> _fetchLrclibExact({
    required String title,
    required String artist,
    required String? album,
    required Duration? duration,
  }) async {
    final query = <String, String>{
      'track_name': title,
      'artist_name': artist,
      if (album != null && album.isNotEmpty) 'album_name': album,
      if (duration != null &&
          duration.inSeconds >= 1 &&
          duration.inSeconds <= 3600)
        'duration': '${duration.inSeconds}',
    };
    final result = await _getJson(Uri.https('lrclib.net', '/api/get', query));
    if (result == null) return null;
    return _parseRecord(result, 'LRCLIB');
  }

  Future<TrackLyrics?> _searchLrclib({
    required String title,
    required String artist,
  }) async {
    final rows = await _getJson(
      Uri.https('lrclib.net', '/api/search', {
        'track_name': title,
        'artist_name': artist,
      }),
    );
    if (rows == null) return null;
    if (rows is! List) {
      throw const LyricsException('LRCLIB returned an invalid search result.');
    }

    final wantedTitle = _normalize(title);
    final wantedArtist = _normalize(artist);
    final matchingRecords =
        rows
            .whereType<Map<String, dynamic>>()
            .where(
              (record) =>
                  _normalize(_stringOrEmpty(record['trackName'])) ==
                      wantedTitle &&
                  _normalize(_stringOrEmpty(record['artistName'])) ==
                      wantedArtist,
            )
            .toList()
          ..sort((first, second) {
            final firstSynced = _stringOrEmpty(first['syncedLyrics'])
                .isNotEmpty;
            final secondSynced = _stringOrEmpty(second['syncedLyrics'])
                .isNotEmpty;
            return (secondSynced ? 1 : 0) - (firstSynced ? 1 : 0);
          });

    for (final record in matchingRecords) {
      final lyrics = _parseRecord(record, 'LRCLIB');
      if (lyrics != null) return lyrics;
    }
    return null;
  }

  Future<TrackLyrics?> _fetchLyricsOvh({
    required String title,
    required String artist,
  }) async {
    final uri = Uri.parse(
      'https://api.lyrics.ovh/v1/'
      '${Uri.encodeComponent(artist)}/${Uri.encodeComponent(title)}',
    );
    final result = await _getJson(uri);
    if (result == null) return null;
    if (result is! Map<String, dynamic>) {
      throw const LyricsException('lyrics.ovh returned an invalid response.');
    }
    final lyrics = _stringOrEmpty(result['lyrics']);
    if (lyrics.trim().isEmpty) return null;
    return TrackLyrics(
      lines: lyrics
          .trim()
          .split(RegExp(r'\r?\n'))
          .map((line) => LyricLine(text: line))
          .toList(growable: false),
      source: 'lyrics.ovh',
    );
  }

  Future<Object?> _getJson(Uri uri) async {
    final request = await _client.getUrl(uri).timeout(_requestTimeout);
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/json')
      ..set(HttpHeaders.userAgentHeader, _clientName)
      ..set('X-User-Agent', _clientName);
    final response = await request.close().timeout(_requestTimeout);
    if (response.statusCode == HttpStatus.notFound) {
      await response.drain<void>();
      return null;
    }
    if (response.statusCode == HttpStatus.tooManyRequests ||
        response.statusCode == HttpStatus.serviceUnavailable) {
      final retryAfterSeconds = int.tryParse(
        response.headers.value(HttpHeaders.retryAfterHeader) ?? '',
      );
      await response.drain<void>();
      throw LyricsRateLimitException(
        'A lyrics provider is temporarily rate-limiting requests.',
        retryAfterSeconds == null ? null : Duration(seconds: retryAfterSeconds),
      );
    }
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw LyricsException(
        'A lyrics provider returned HTTP ${response.statusCode}.',
      );
    }

    final contentType = response.headers.contentType?.mimeType;
    if (contentType != 'application/json') {
      await response.drain<void>();
      throw const LyricsException('A lyrics provider returned non-JSON data.');
    }
    final body = await utf8.decoder
        .bind(response)
        .join()
        .timeout(_requestTimeout);
    try {
      return jsonDecode(body);
    } on FormatException {
      throw const LyricsException('A lyrics provider returned invalid JSON.');
    }
  }

  TrackLyrics? _parseRecord(Object? value, String source) {
    if (value is! Map<String, dynamic>) {
      throw const LyricsException('LRCLIB returned an invalid lyrics record.');
    }
    if (value['instrumental'] == true) {
      return TrackLyrics(lines: const [], source: source, instrumental: true);
    }

    final synced = _stringOrEmpty(value['syncedLyrics']);
    final syncedLines = synced.isEmpty
        ? const <LyricLine>[]
        : parseSyncedLyrics(synced);
    if (syncedLines.isNotEmpty) {
      return TrackLyrics(lines: syncedLines, source: source, isSynced: true);
    }
    final plain = _stringOrEmpty(value['plainLyrics']);
    if (plain.trim().isEmpty) return null;
    return TrackLyrics(
      lines: plain
          .trim()
          .split(RegExp(r'\r?\n'))
          .map((line) => LyricLine(text: line))
          .toList(growable: false),
      source: source,
    );
  }

  static List<LyricLine> parseSyncedLyrics(String value) {
    final timePattern = RegExp(r'\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]');
    final lines = <LyricLine>[];
    for (final rawLine in value.split(RegExp(r'\r?\n'))) {
      final matches = timePattern.allMatches(rawLine).toList();
      if (matches.isEmpty) continue;
      final text = rawLine.substring(matches.last.end).trim();
      if (text.isEmpty) continue;
      for (final match in matches) {
        final minutes = int.parse(match.group(1)!);
        final seconds = int.parse(match.group(2)!);
        final fraction = match.group(3) ?? '';
        final milliseconds = fraction.isEmpty
            ? 0
            : int.parse(fraction.padRight(3, '0'));
        lines.add(
          LyricLine(
            text: text,
            start: Duration(
              minutes: minutes,
              seconds: seconds,
              milliseconds: milliseconds,
            ),
          ),
        );
      }
    }
    lines.sort((first, second) => first.start!.compareTo(second.start!));
    return List.unmodifiable(lines);
  }

  static String _normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  static String _stringOrEmpty(Object? value) => value is String ? value : '';
}
