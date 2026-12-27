// Unofficial, unauthenticated YouTube Music radio recommendations.
// Uses the public WEB_REMIX Innertube "next" endpoint. Google does not
// publish this as a supported API, so callers must retain a fallback source.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/track.dart';

class YoutubeMusicRecommendations {
  YoutubeMusicRecommendations()
      : _http = HttpClient()
          ..connectionTimeout = const Duration(seconds: 12)
          ..idleTimeout = const Duration(seconds: 15);

  final HttpClient _http;
  static const _endpoint =
      'https://music.youtube.com/youtubei/v1/next?prettyPrint=false';
  static const _clientVersion = '1.20261217.01.00';

  Future<List<Track>> radioForVideo(
    String videoId, {
    int limit = 20,
  }) async {
    if (videoId.trim().isEmpty) return const [];

    final tracks = <Track>[];
    final seen = <String>{videoId};
    final visitedEndpoints = <String>{};
    var endpoint = <String, dynamic>{
      'videoId': videoId,
      'playlistId': 'RDAMVM$videoId',
    };

    // YouTube Music's first response is only the initial radio page. Its
    // automix preview contains a watchPlaylistEndpoint for the next
    // recommendation mix. Follow those endpoints so the queue is built from
    // the selected song's evolving radio, rather than one short panel.
    for (var page = 0; page < 4 && tracks.length < limit; page++) {
      final signature = [
        endpoint['videoId'] ?? '',
        endpoint['playlistId'] ?? '',
        endpoint['playlistSetVideoId'] ?? '',
        endpoint['index'] ?? '',
        endpoint['params'] ?? '',
      ].join('|');
      if (!visitedEndpoints.add(signature)) break;

      final decoded = await _requestNext(endpoint);
      _visit(decoded, (renderer) {
        if (tracks.length >= limit) return;
        final id = renderer['videoId'] as String?;
        if (id == null || id.isEmpty || !seen.add(id)) return;

        final title = _runsText(renderer['title']) ??
            _simpleText(renderer['title']);
        if (title == null || title.trim().isEmpty) return;
        final artist = _runsText(renderer['shortBylineText']) ??
            _runsText(renderer['longBylineText']) ??
            _simpleText(renderer['shortBylineText']) ??
            'YouTube Music';
        final duration = _durationMs(
          _simpleText(renderer['lengthText']) ??
              _runsText(renderer['lengthText']),
        );
        final artwork = _thumbnail(renderer['thumbnail']);
        tracks.add(Track(
          id: 'yt:$id',
          title: title.trim(),
          artist: artist.trim(),
          path: 'https://www.youtube.com/watch?v=$id',
          durationMs: duration,
          artworkUri: artwork,
          videoId: id,
        ));
      });

      if (tracks.length >= limit) break;
      final automixEndpoint = _findAutomixEndpoint(decoded);
      if (automixEndpoint == null) break;
      endpoint = automixEndpoint;
    }

    return tracks;
  }

  Future<Map<String, dynamic>> _requestNext(
    Map<String, dynamic> endpoint,
  ) async {
    final request = await _http.postUrl(Uri.parse(_endpoint))
        .timeout(const Duration(seconds: 12));
    request.headers
      ..set(HttpHeaders.contentTypeHeader, 'application/json; charset=UTF-8')
      ..set(HttpHeaders.acceptHeader, 'application/json')
      ..set('Origin', 'https://music.youtube.com')
      ..set(HttpHeaders.refererHeader, 'https://music.youtube.com/')
      ..set(HttpHeaders.userAgentHeader, 'com.google.android.youtube/20.10.38');

    final payload = <String, dynamic>{
      'context': {
        'client': {
          'clientName': 'WEB_REMIX',
          'clientVersion': _clientVersion,
          'hl': 'en',
          'gl': 'US',
        },
      },
    };
    for (final key in const [
      'videoId',
      'playlistId',
      'playlistSetVideoId',
      'index',
      'params',
    ]) {
      final value = endpoint[key];
      if (value != null) payload[key] = value;
    }
    request.write(jsonEncode(payload));

    final response = await request.close()
        .timeout(const Duration(seconds: 12));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.drain<void>();
      throw HttpException(
        'YouTube Music radio returned HTTP ${response.statusCode}.',
        uri: Uri.parse(_endpoint),
      );
    }
    final body = await response.transform(utf8.decoder).join();
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid YouTube Music response.');
    }
    return decoded;
  }

  Map<String, dynamic>? _findAutomixEndpoint(Object? value) {
    if (value is Map<String, dynamic>) {
      final preview = value['automixPreviewVideoRenderer'];
      if (preview is Map<String, dynamic>) {
        final content = preview['content'];
        if (content is Map<String, dynamic>) {
          final automix = content['automixPlaylistVideoRenderer'];
          if (automix is Map<String, dynamic>) {
            final navigation = automix['navigationEndpoint'];
            if (navigation is Map<String, dynamic>) {
              final watch = navigation['watchPlaylistEndpoint'];
              if (watch is Map<String, dynamic>) {
                return Map<String, dynamic>.from(watch);
              }
            }
          }
        }
      }
      for (final child in value.values) {
        final found = _findAutomixEndpoint(child);
        if (found != null) return found;
      }
    } else if (value is List) {
      for (final child in value) {
        final found = _findAutomixEndpoint(child);
        if (found != null) return found;
      }
    }
    return null;
  }

  void _visit(Object? value, void Function(Map<String, dynamic>) visit) {
    if (value is Map<String, dynamic>) {
      final renderer = value['playlistPanelVideoRenderer'];
      if (renderer is Map<String, dynamic>) visit(renderer);
      for (final child in value.values) {
        if (child is Map || child is List) _visit(child, visit);
      }
    } else if (value is List) {
      for (final child in value) {
        if (child is Map || child is List) _visit(child, visit);
      }
    }
  }

  String? _simpleText(Object? value) {
    if (value is! Map) return null;
    final text = value['simpleText'];
    return text is String ? text : null;
  }

  String? _runsText(Object? value) {
    if (value is! Map) return null;
    final runs = value['runs'];
    if (runs is! List) return null;
    final parts = <String>[];
    for (final run in runs) {
      if (run is Map && run['text'] is String) {
        parts.add(run['text'] as String);
      }
    }
    final result = parts.join().trim();
    return result.isEmpty ? null : result;
  }

  String? _thumbnail(Object? value) {
    if (value is! Map) return null;
    final thumbnails = value['thumbnails'];
    if (thumbnails is! List || thumbnails.isEmpty) return null;
    for (final item in thumbnails.reversed) {
      if (item is Map && item['url'] is String) {
        return item['url'] as String;
      }
    }
    return null;
  }

  int _durationMs(String? raw) {
    if (raw == null || raw.isEmpty) return 0;
    final parts = raw.split(':');
    if (parts.any((part) => int.tryParse(part) == null)) return 0;
    var seconds = 0;
    for (final part in parts) {
      seconds = seconds * 60 + int.parse(part);
    }
    return seconds * 1000;
  }

  void close() => _http.close(force: true);
}
