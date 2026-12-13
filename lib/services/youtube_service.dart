// just_audio's StreamAudioSource is experimental but is the supported way to
// stream remote audio with byte-range seeking.
// ignore_for_file: experimental_member_use

import 'dart:convert';
import 'dart:io';

import 'package:just_audio/just_audio.dart';
import 'package:newpipeextractor_dart/newpipeextractor_dart.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../models/track.dart';

/// Thin wrapper around [YoutubeExplode] that turns YouTube videos into Pulse
/// [Track]s and resolves playable audio URLs on demand.
class YoutubeService {
  YoutubeService({YoutubeExplode? client})
    : _explode = client ?? YoutubeExplode() {
    _http.autoUncompress = false;
    _http.connectionTimeout = const Duration(seconds: 20);
  }

  /// `sp` value that restricts a YouTube search to videos only.
  static const _videoSearchFilter = 'EgIQAQ%253D%253D';

  final YoutubeExplode _explode;
  final HttpClient _http = HttpClient();
  final YoutubeHttpClient _searchHttp = YoutubeHttpClient();
  final Map<String, _CachedAudioStream> _audioCache = {};
  final List<String> _diagnostics = [];
  String? _visitorData;
  bool _visitorDataLoaded = false;

  /// Recent streaming/search errors, newest last. Surfaced in Settings so
  /// playback failures can be reported without logcat access.
  List<String> get diagnostics => List.unmodifiable(_diagnostics);

  void _logDiagnostic(String message) {
    _diagnostics.add('${DateTime.now().toIso8601String()} $message');
    if (_diagnostics.length > 40) _diagnostics.removeAt(0);
  }

  Future<List<Track>> searchTracks(String query, {int limit = 20}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    // youtube_explode_dart 3.1.0's HTML search parser crashes on the current
    // YouTube markup, so the search page is parsed here instead.
    final url =
        'https://www.youtube.com/results?search_query=${Uri.encodeQueryComponent(trimmed)}&sp=$_videoSearchFilter';
    final html = await _searchHttp.getString(url);
    final data = _extractInitialData(html);
    if (data == null) return const [];

    final tracks = <Track>[];
    for (final renderer in _videoRenderers(data)) {
      final track = _trackFromRenderer(renderer);
      if (track == null) continue;
      tracks.add(track);
      if (tracks.length >= limit) break;
    }
    return tracks;
  }

  Future<Uri> resolveAudioUri(String videoId) async =>
      (await _resolveAudioStream(videoId)).uri;

  Future<_CachedAudioStream> _resolveAudioStream(String videoId) async {
    try {
      return await _resolveAudioStreamInner(videoId);
    } catch (error) {
      _logDiagnostic('resolve $videoId failed: $error');
      rethrow;
    }
  }

  Future<_CachedAudioStream> _resolveAudioStreamInner(String videoId) async {
    final cached = _audioCache[videoId];
    if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
      return cached;
    }
    // Skip the watch page entirely: YouTube now bot-checks it ("Sign in to
    // confirm you're not a bot"), which surfaced as VideoUnavailableException.
    // Innertube clients are tried one at a time; the first that returns a
    // playable manifest wins. visitorData is injected into each client
    // context because YouTube's bot check rejects anonymous player calls.
    Object? lastError;
    for (final client in _streamClients(await _getVisitorData())) {
      final name = client.payload['context']?['client']?['clientName'];
      try {
        final manifest = await _explode.videos.streamsClient.getManifest(
          videoId,
          ytClients: [client],
          requireWatchPage: false,
        );
        final List<StreamInfo> candidates = manifest.audioOnly.isNotEmpty
            ? manifest.audioOnly
            : manifest.audio;
        if (candidates.isEmpty) {
          throw StateError('No audio stream is available for this video.');
        }
        // Prefer AAC-in-MP4: it plays far more reliably through ExoPlayer
        // (just_audio on Android) than Opus-in-WebM, which otherwise fails
        // as a "source error".
        final mp4 = candidates
            .where(
              (stream) => stream.container.name.toLowerCase().contains('mp4'),
            )
            .toList();
        final chosen = (mp4.isNotEmpty ? mp4 : candidates)
            .withHighestBitrate();
        final isMp4 = chosen.container.name.toLowerCase().contains('mp4');
        final resolved = _CachedAudioStream(
          chosen.url,
          isMp4 ? 'audio/mp4' : 'audio/webm',
          DateTime.now().add(const Duration(minutes: 30)),
        );
        _audioCache[videoId] = resolved;
        return resolved;
      } catch (error) {
        lastError = error;
        _logDiagnostic('client $name failed for $videoId: $error');
      }
    }
    // Innertube clients are still bot-checked on flagged IPs, so fall back to
    // NewPipeExtractor (the library NewPipe itself uses), which tries many
    // more clients and content styles before giving up.
    try {
      return await _resolveViaNewPipe(videoId);
    } catch (error) {
      _logDiagnostic('newpipe $videoId failed: $error');
    }
    throw lastError ??
        StateError('No YouTube client could resolve this video.');
  }

  /// Resolves an audio-only URL through NewPipeExtractor. Prefers AAC/M4A
  /// because ExoPlayer handles it more reliably than Opus/WebM.
  Future<_CachedAudioStream> _resolveViaNewPipe(String videoId) async {
    final video = await VideoExtractor.getStream(
      'https://www.youtube.com/watch?v=$videoId',
    );
    final stream =
        video.audioWithBestAacQuality ?? video.audioWithHighestQuality;
    final url = stream?.url;
    if (stream == null || url == null || url.isEmpty) {
      throw StateError('NewPipe found no playable audio stream.');
    }
    final mimeType = (stream.formatMimeType ?? '').toLowerCase();
    final resolved = _CachedAudioStream(
      Uri.parse(url),
      mimeType.startsWith('audio/') ? mimeType : 'audio/webm',
      DateTime.now().add(const Duration(hours: 5)),
    );
    _audioCache[videoId] = resolved;
    return resolved;
  }

  /// Innertube clients tried in order. iOS manages its own visitorData; the
  /// rest get ours injected so the player endpoint sees a consistent visitor.
  List<YoutubeApiClient> _streamClients(String? visitorData) => [
    _withVisitorData(YoutubeApiClient.androidSdkless, visitorData),
    _withVisitorData(YoutubeApiClient.androidMusic, visitorData),
    YoutubeApiClient.ios,
    _withVisitorData(YoutubeApiClient.androidVr, visitorData),
    _withVisitorData(YoutubeApiClient.mweb, visitorData),
    _withVisitorData(YoutubeApiClient.tv, visitorData),
  ];

  YoutubeApiClient _withVisitorData(
    YoutubeApiClient base,
    String? visitorData,
  ) {
    if (visitorData == null) return base;
    final payload =
        jsonDecode(jsonEncode(base.payload)) as Map<String, dynamic>;
    final client = payload['context']?['client'];
    if (client is Map<String, dynamic>) {
      client['visitorData'] = visitorData;
    }
    return YoutubeApiClient(payload, base.apiUrl, headers: base.headers);
  }

  /// Fetches a YouTube visitor id once per session. Bot checks on the player
  /// endpoint are much more likely to pass with one attached.
  Future<String?> _getVisitorData() async {
    if (_visitorDataLoaded) return _visitorData;
    _visitorDataLoaded = true;
    try {
      var response = await _searchHttp.getString(
        'https://www.youtube.com/sw.js_data',
        headers: const {
          'User-Agent':
              'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip',
          'Content-Type': 'application/json',
        },
      );
      if (response.startsWith(")]}'")) response = response.substring(4);
      final data = jsonDecode(response);
      final value = data[0][2][0][0][13];
      if (value is String && value.isNotEmpty) _visitorData = value;
    } catch (_) {
      // Visitor data is best-effort; clients still work without it.
    }
    return _visitorData;
  }

  /// Opens a byte-range request for [videoId] and adapts it to a
  /// [StreamAudioResponse] for just_audio. Resolves the stream URL lazily and
  /// re-resolves once if the cached URL has expired.
  Future<StreamAudioResponse> openAudioStream(
    String videoId,
    int? start,
    int? end,
  ) async {
    var stream = await _resolveAudioStream(videoId);
    var response = await _sendRangeRequest(stream.uri, start, end);
    if (response.statusCode == HttpStatus.forbidden ||
        response.statusCode == HttpStatus.gone) {
      await response.drain<void>();
      _audioCache.remove(videoId);
      stream = await _resolveAudioStream(videoId);
      response = await _sendRangeRequest(stream.uri, start, end);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _logDiagnostic(
        'stream $videoId range=$start-$end -> HTTP ${response.statusCode}',
      );
    }

    final isPartial = response.statusCode == HttpStatus.partialContent;
    final contentRange = response.headers.value(HttpHeaders.contentRangeHeader);
    int? sourceLength;
    int? contentLength = response.contentLength >= 0
        ? response.contentLength
        : null;
    if (contentRange != null) {
      final match = RegExp(r'bytes\s+(\d+)-(\d+)/(\d+|\*)')
          .firstMatch(contentRange);
      if (match != null) {
        final rangeStart = int.tryParse(match[1]!);
        final rangeEnd = int.tryParse(match[2]!);
        if (rangeStart != null && rangeEnd != null && rangeEnd >= rangeStart) {
          contentLength ??= rangeEnd - rangeStart + 1;
        }
        if (match[3] != '*') {
          sourceLength = int.tryParse(match[3]!);
        }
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

  Future<HttpClientResponse> _sendRangeRequest(
    Uri uri,
    int? start,
    int? end,
  ) async {
    final request = await _http.getUrl(uri);
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    if (start != null) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-${end ?? ''}');
    }
    return request.close();
  }

  Map<String, dynamic>? _extractInitialData(String html) {
    final marker = html.indexOf('ytInitialData');
    if (marker < 0) return null;
    final start = html.indexOf('{', marker);
    if (start < 0) return null;
    final slice = _sliceJsonObject(html, start);
    if (slice == null) return null;
    try {
      final decoded = json.decode(slice);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  /// Returns the substring of [source] starting at [start] that spans exactly
  /// one balanced `{...}` object, respecting escaped quotes inside strings.
  String? _sliceJsonObject(String source, int start) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var index = start; index < source.length; index++) {
      final unit = source.codeUnitAt(index);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (unit == 0x5C) {
          escaped = true;
        } else if (unit == 0x22) {
          inString = false;
        }
        continue;
      }
      if (unit == 0x22) {
        inString = true;
      } else if (unit == 0x7B) {
        depth++;
      } else if (unit == 0x7D) {
        depth--;
        if (depth == 0) return source.substring(start, index + 1);
      }
    }
    return null;
  }

  List<Map<String, dynamic>> _videoRenderers(Map<String, dynamic> data) {
    final renderers = <Map<String, dynamic>>[];
    void collect(dynamic node) {
      if (node is Map) {
        final video = node['videoRenderer'];
        if (video is Map) {
          renderers.add(video.cast<String, dynamic>());
          return;
        }
        for (final value in node.values) {
          collect(value);
        }
      } else if (node is List) {
        for (final item in node) {
          collect(item);
        }
      }
    }

    collect(data);
    return renderers;
  }

  Track? _trackFromRenderer(Map<String, dynamic> renderer) {
    final videoId = renderer['videoId'];
    if (videoId is! String || videoId.isEmpty) return null;
    final title = _runsText(renderer['title']);
    if (title == null) return null;
    final author =
        _runsText(renderer['ownerText']) ??
        _runsText(renderer['longBylineText']) ??
        _runsText(renderer['shortBylineText']);
    return Track(
      id: 'yt:$videoId',
      title: title,
      artist: author ?? 'YouTube',
      path: 'https://www.youtube.com/watch?v=$videoId',
      durationMs: _parseDurationMs(_simpleText(renderer['lengthText'])),
      artworkUri: _bestThumbnailUrl(renderer['thumbnail']),
      videoId: videoId,
    );
  }

  String? _runsText(dynamic node) {
    if (node is! Map) return null;
    final runs = node['runs'];
    if (runs is List) {
      final buffer = StringBuffer();
      for (final run in runs) {
        if (run is Map && run['text'] is String) buffer.write(run['text']);
      }
      final text = buffer.toString().trim();
      if (text.isNotEmpty) return text;
    }
    return _simpleText(node);
  }

  String? _simpleText(dynamic node) {
    if (node is Map && node['simpleText'] is String) {
      final text = (node['simpleText'] as String).trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  int _parseDurationMs(String? text) {
    if (text == null) return 0;
    var seconds = 0;
    for (final part in text.split(':')) {
      final value = int.tryParse(part.trim());
      if (value == null) return 0;
      seconds = seconds * 60 + value;
    }
    return seconds * 1000;
  }

  String? _bestThumbnailUrl(dynamic thumbnail) {
    if (thumbnail is! Map) return null;
    final thumbnails = thumbnail['thumbnails'];
    if (thumbnails is! List) return null;
    String? best;
    var bestWidth = -1;
    for (final item in thumbnails) {
      if (item is! Map) continue;
      final url = item['url'];
      if (url is! String) continue;
      final width = item['width'];
      final value = width is int ? width : 0;
      if (value >= bestWidth) {
        bestWidth = value;
        best = url;
      }
    }
    return best;
  }

  void close() {
    _explode.close();
    _searchHttp.close();
    _http.close(force: true);
  }
}

class _CachedAudioStream {
  const _CachedAudioStream(this.uri, this.mimeType, this.expiresAt);

  final Uri uri;
  final String mimeType;
  final DateTime expiresAt;
}

/// A [StreamAudioSource] that resolves the YouTube audio URL lazily, the moment
/// a track is about to play. This keeps the queue cheap to build (only the
/// current track hits the network) and sidesteps short-lived stream URLs by
/// re-resolving on every request.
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
///
/// The feed cycles through a curated pool of search seeds and appends a small
/// batch at a time, so the list populates gradually as the user scrolls while
/// never showing the same video twice.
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

  /// Appends up to [batchSize] fresh tracks and returns only the new entries.
  Future<List<Track>> loadMore({int batchSize = 6}) async {
    if (_loading) return const [];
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
