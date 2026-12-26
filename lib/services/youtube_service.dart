// Android-native YouTube extraction backed by NewPipe Extractor.
//
// Stream URLs are signed and temporary. They are deliberately cached only in
// memory and re-extracted when the origin rejects a request.
import 'dart:async';
import 'dart:io';

import 'package:just_audio/just_audio.dart';
import 'package:yt_extractor/yt_extractor.dart';

import '../models/track.dart';

class YoutubeService {
  YoutubeService({YtExtractor? extractor})
      : _extractor = extractor ??
            YtExtractor(timeout: const Duration(seconds: 75)) {
    _http.autoUncompress = false;
    _http.connectionTimeout = const Duration(seconds: 20);
  }

  final YtExtractor _extractor;
  final HttpClient _http = HttpClient()
    ..autoUncompress = false
    ..connectionTimeout = const Duration(seconds: 20);
  final Map<String, _CachedAudioStream> _audioCache = {};
  // Coalesce simultaneous loads for the same video. just_audio can issue
  // overlapping range requests while preparing a source; without this guard
  // each request may trigger a separate NewPipe extraction.
  final Map<String, Future<_CachedAudioStream>> _audioResolutions = {};
  final List<String> _diagnostics = [];

  List<String> get diagnostics => List.unmodifiable(_diagnostics);

  void clearDiagnostics() => _diagnostics.clear();

  void _logDiagnostic(String message) {
    _diagnostics.add('${DateTime.now().toIso8601String()} $message');
    if (_diagnostics.length > 40) _diagnostics.removeAt(0);
  }

  Future<void> initialize() => _extractor.init();

  Future<List<Track>> searchTracks(String query, {int limit = 20}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    try {
      final page = await _extractor.search(
        trimmed,
        filter: SearchFilter.videos,
      );
      final tracks = <Track>[];
      for (final item in page.items) {
        final videoId = _videoIdFromUrl(item.url);
        if (videoId == null) continue;
        tracks.add(
          Track(
            id: 'yt:$videoId',
            title: item.name,
            artist: item.uploaderName ?? 'YouTube',
            path: 'https://www.youtube.com/watch?v=$videoId',
            durationMs: (item.duration ?? 0) * 1000,
            artworkUri: item.thumbnailUrl,
            videoId: videoId,
          ),
        );
        if (tracks.length >= limit) break;
      }
      return tracks;
    } catch (error) {
      _logDiagnostic('search "$trimmed" failed: $error');
      rethrow;
    }
  }

  String? _videoIdFromUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    if (host == 'youtu.be' || host.endsWith('.youtu.be')) {
      return uri.pathSegments.isEmpty ? null : uri.pathSegments.first;
    }
    if (host.contains('youtube.com') || host.contains('youtube-nocookie.com')) {
      final id = uri.queryParameters['v'];
      if (id != null && id.isNotEmpty) return id;
      final segments = uri.pathSegments;
      final marker = segments.indexWhere(
        (part) => part == 'shorts' || part == 'live' || part == 'embed',
      );
      if (marker >= 0 && marker + 1 < segments.length) {
        return segments[marker + 1];
      }
    }
    return null;
  }

  Future<Uri> resolveAudioUri(String videoId) async =>
      (await _resolveAudioStream(videoId)).uri;

  Future<String> resolveAudioMimeType(String videoId) async =>
      (await _resolveAudioStream(videoId)).mimeType;

  Future<_CachedAudioStream> _resolveAudioStream(String videoId) async {
    final cached = _audioCache[videoId];
    if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
      return cached;
    }

    final pending = _audioResolutions[videoId];
    if (pending != null) return pending;

    final resolution = _extractAudioStream(videoId);
    _audioResolutions[videoId] = resolution;
    try {
      return await resolution;
    } finally {
      if (identical(_audioResolutions[videoId], resolution)) {
        _audioResolutions.remove(videoId);
      }
    }
  }

  Future<_CachedAudioStream> _extractAudioStream(String videoId) async {
    try {
      final info = await _extractor.getStreamInfo(
        'https://www.youtube.com/watch?v=$videoId',
      );
      if (info.audioStreams.isEmpty) {
        throw StateError('NewPipe returned no audio streams for $videoId.');
      }

      // Prefer AAC/M4A because it is the most predictable format for Android
      // hardware decoders. Fall back to the highest-bitrate available stream.
      final mp4Streams = info.audioStreams.where((stream) {
        final format = (stream.format ?? '').toLowerCase();
        final codec = (stream.codec ?? '').toLowerCase();
        return format.contains('m4a') ||
            format.contains('mp4') ||
            codec.contains('mp4a');
      }).toList()
        ..sort((a, b) => b.averageBitrate.compareTo(a.averageBitrate));

      final candidates = [...info.audioStreams]
        ..sort((a, b) => b.averageBitrate.compareTo(a.averageBitrate));
      final selected = mp4Streams.isNotEmpty
          ? mp4Streams.first
          : candidates.first;
      final format = (selected.format ?? '').toLowerCase();
      final codec = (selected.codec ?? '').toLowerCase();
      final mimeType = format.contains('m4a') ||
              format.contains('mp4') ||
              codec.contains('mp4a')
          ? 'audio/mp4'
          : codec.contains('opus') || format.contains('webm')
              ? 'audio/webm'
              : 'audio/mpeg';

      final resolved = _CachedAudioStream(
        Uri.parse(selected.url),
        mimeType,
        // The extractor documents signed stream URLs as expiring in roughly
        // six hours. Refresh after three hours to avoid playing stale URLs.
        DateTime.now().add(const Duration(hours: 3)),
      );
      _audioCache[videoId] = resolved;
      _logDiagnostic(
        'resolved $videoId format=${selected.format} '
        'codec=${selected.codec} bitrate=${selected.averageBitrate}',
      );
      return resolved;
    } catch (error) {
      _logDiagnostic('resolve $videoId failed: $error');
      rethrow;
    }
  }

  Future<StreamAudioResponse> openAudioStream(
    String videoId,
    int? start,
    int? end,
  ) async {
    var stream = await _resolveAudioStream(videoId);
    var response = await _sendRangeRequest(stream.uri, start, end);

    // Signed URLs can be revoked before their advertised expiry. Resolve once
    // more on 403/410, then report the actual HTTP error to just_audio.
    if (response.statusCode == HttpStatus.forbidden ||
        response.statusCode == HttpStatus.gone) {
      final expiredStatus = response.statusCode;
      await response.drain<void>();
      _audioCache.remove(videoId);
      stream = await _resolveAudioStream(videoId);
      response = await _sendRangeRequest(stream.uri, start, end);
      _logDiagnostic(
        'refreshed $videoId after HTTP $expiredStatus; '
        'retry HTTP ${response.statusCode}',
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      _logDiagnostic(
        'stream $videoId range=$start-$end -> HTTP ${response.statusCode}',
      );
      await response.drain<void>();
      throw HttpException(
        'Audio stream request failed with HTTP ${response.statusCode}.',
        uri: stream.uri,
      );
    }

    final isPartial = response.statusCode == HttpStatus.partialContent;
    final contentRange = response.headers.value(HttpHeaders.contentRangeHeader);
    int? sourceLength;
    int? contentLength =
        response.contentLength >= 0 ? response.contentLength : null;
    if (contentRange != null) {
      final match =
          RegExp(r'bytes\s+(\d+)-(\d+)/(\d+|\*)')
              .firstMatch(contentRange);
      if (match != null) {
        final rangeStart = int.tryParse(match[1]!);
        final rangeEnd = int.tryParse(match[2]!);
        if (rangeStart != null && rangeEnd != null && rangeEnd >= rangeStart) {
          contentLength ??= rangeEnd - rangeStart + 1;
        }
        if (match[3] != '*') sourceLength = int.tryParse(match[3]!);
      }
    }
    if (sourceLength == null && !isPartial) sourceLength = contentLength;

    return StreamAudioResponse(
      sourceLength: sourceLength,
      contentLength: contentLength,
      offset: isPartial && start != null ? start : 0,
      stream: response,
      contentType: stream.mimeType,
    );
  }

  /// Opens one verified byte range for the offline downloader.
  /// Throws UnsupportedError when the origin ignores Range so callers can
  /// safely fall back to a normal sequential transfer.
  Future<StreamAudioResponse> openDownloadRange(
    String videoId,
    int start,
    int end,
  ) async {
    if (start < 0 || end < start) {
      throw ArgumentError('Invalid download byte range.');
    }
    var stream = await _resolveAudioStream(videoId);
    var response = await _sendRangeRequest(stream.uri, start, end);
    if (response.statusCode == HttpStatus.forbidden ||
        response.statusCode == HttpStatus.gone) {
      final status = response.statusCode;
      await response.drain<void>();
      _audioCache.remove(videoId);
      stream = await _resolveAudioStream(videoId);
      response = await _sendRangeRequest(stream.uri, start, end);
      _logDiagnostic('download range refreshed $videoId after HTTP $status; retry HTTP ${response.statusCode}');
    }
    if (response.statusCode == HttpStatus.ok) {
      // Cancel rather than drain: some CDNs ignore Range and would otherwise
      // make this one-byte capability probe download the entire song.
      await response.listen((_) {}).cancel();
      throw UnsupportedError('The audio origin does not support byte ranges.');
    }
    if (response.statusCode != HttpStatus.partialContent) {
      final status = response.statusCode;
      await response.drain<void>();
      throw HttpException('Download range failed with HTTP $status.', uri: stream.uri);
    }
    final contentRange = response.headers.value(HttpHeaders.contentRangeHeader);
    final match = contentRange == null
        ? null
        : RegExp(r'bytes\s+(\d+)-(\d+)/(\d+|\*)').firstMatch(contentRange);
    if (match == null ||
        int.tryParse(match[1]!) != start ||
        int.tryParse(match[2]!) != end) {
      await response.listen((_) {}).cancel();
      throw HttpException('The server returned an invalid byte range.', uri: stream.uri);
    }
    final sourceLength = match[3] == '*' ? null : int.tryParse(match[3]!);
    final contentLength = response.contentLength >= 0
        ? response.contentLength
        : end - start + 1;
    return StreamAudioResponse(
      sourceLength: sourceLength,
      contentLength: contentLength,
      offset: start,
      stream: response,
      contentType: stream.mimeType,
    );
  }

  Future<HttpClientResponse> _sendRangeRequest(
    Uri uri,
    int? start,
    int? end,
  ) async {
    final request = await _http.getUrl(uri);
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    request.headers.set(HttpHeaders.userAgentHeader, 'com.google.android.youtube/20.10.38');
    if (start != null) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-${end ?? ''}');
    }
    return request.close();
  }

  void close() {
    _http.close(force: true);
  }
}

class _CachedAudioStream {
  const _CachedAudioStream(this.uri, this.mimeType, this.expiresAt);

  final Uri uri;
  final String mimeType;
  final DateTime expiresAt;
}

class YoutubeStreamAudioSource extends StreamAudioSource {
  YoutubeStreamAudioSource({
    required this.videoId,
    required this.service,
    super.tag,
  });

  final String videoId;
  final YoutubeService service;

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) =>
      service.openAudioStream(videoId, start, end);
}

/// Generates an endless, non-repeating feed of tracks for the Discover page.
class DiscoverFeed {
  DiscoverFeed(this._service);

  static const defaultSeeds = <String>[
    'top hits this week',
    'afrobeats playlist',
    'chill vibes music',
    'hip hop essentials',
    'pop hits 2026',
    'rnb soul mix',
    'amapiano mix',
    'lofi study beats',
    'acoustic covers',
    'gospel worship songs',
    'dance party anthems',
    'throwback classics',
    'indie alternative mix',
    'latin reggaeton hits',
    'jazz night sessions',
    'electronic dance mix',
  ];

  final YoutubeService _service;
  final List<Track> tracks = [];
  final List<Track> _buffer = [];
  final Set<String> _seen = {};
  final List<String> _seeds = [];
  int _seedCursor = 0;
  bool _loading = false;
  String? _error;

  bool get loading => _loading;
  String? get error => _error;

  Future<void> reset(List<String> seeds) async {
    tracks.clear();
    _buffer.clear();
    _seen.clear();
    _seeds
      ..clear()
      ..addAll(seeds.isEmpty ? defaultSeeds : seeds);
    _seedCursor = 0;
    _error = null;
  }

  Future<List<Track>> loadMore({int batchSize = 6}) async {
    if (_loading || _seeds.isEmpty) return const [];
    _loading = true;
    try {
      final added = <Track>[];
      var attempts = 0;
      while (added.length < batchSize) {
        if (_buffer.isEmpty) {
          if (attempts >= _seeds.length * 2) break;
          await _fillBuffer();
          attempts++;
          if (_buffer.isEmpty) continue;
        }
        added.add(_buffer.removeAt(0));
      }
      tracks.addAll(added);
      return added;
    } finally {
      _loading = false;
    }
  }

  Future<void> _fillBuffer() async {
    final query = _seeds[_seedCursor % _seeds.length];
    _seedCursor++;
    try {
      final results = await _service.searchTracks(query, limit: 20);
      for (final track in results) {
        final videoId = track.videoId;
        if (videoId == null || !_seen.add(videoId)) continue;
        _buffer.add(track);
      }
    } catch (error) {
      _error = error.toString();
    }
  }
}
