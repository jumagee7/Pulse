import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/track.dart';

class MediaCatalog {
  static const _channel = MethodChannel('com.pulse/media');
  static const _artworkCacheLimit = 512;
  static final _artworkCache = <String, Future<Uint8List?>>{};

  Future<int> get androidSdkInt async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return 0;
    return await _channel.invokeMethod<int>('androidSdkInt') ?? 0;
  }

  void setIncomingAudioIntentHandler(
    Future<void> Function(Map<String, String> incoming) handler,
  ) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'incomingAudioIntent') return;
      final raw = call.arguments;
      if (raw is! Map) return;
      final incoming = <String, String>{
        'uri': raw['uri']?.toString() ?? '',
        'mimeType': raw['mimeType']?.toString() ?? 'audio/*',
        'title': raw['title']?.toString() ?? 'Audio file',
      };
      if (incoming['uri']!.isNotEmpty) await handler(incoming);
    });
  }

  Future<Map<String, String>?> consumeIncomingAudioIntent() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    final values = await _channel.invokeMapMethod<Object?, Object?>(
      'consumeIncomingAudioIntent',
    );
    if (values == null) return null;
    final uri = values['uri'] as String?;
    if (uri == null || uri.isEmpty) return null;
    return {
      'uri': uri,
      'mimeType': values['mimeType'] as String? ?? 'audio/*',
      'title': values['title'] as String? ?? 'Audio file',
    };
  }

  Future<List<Track>> scanAudio() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return [];
    final rows = await _channel.invokeListMethod<Object?>('scanAudio') ?? [];
    return rows
        .whereType<Map<Object?, Object?>>()
        .map(
          (row) => Track(
            id: row['id']! as String,
            title: row['title']! as String,
            artist: row['artist']! as String,
            path: row['uri']! as String,
            durationMs: row['duration'] as int? ?? 0,
            artworkUri: row['artworkUri'] as String?,
          ),
        )
        .toList();
  }

  Future<bool> deleteAudio(Track track) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError(
        'Deleting device audio is only supported on Android.',
      );
    }
    return await _channel.invokeMethod<bool>('deleteAudio', {
          'uri': track.path,
        }) ??
        false;
  }

  Future<void> shareAudio(Track track) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError(
        'Sharing device audio is only supported on Android.',
      );
    }
    await _channel.invokeMethod<void>('shareAudio', {'uri': track.path});
  }

  Future<bool> setAsSystemSound(Track track, String type) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError('System sounds can only be set on Android.');
    }
    if (!const {'ringtone', 'alarm', 'notification'}.contains(type)) {
      throw ArgumentError.value(type, 'type');
    }
    return await _channel.invokeMethod<bool>('setAudioAs', {
          'uri': track.path,
          'type': type,
        }) ??
        false;
  }

  Future<List<VideoTrack>> scanVideos() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return [];
    final rows = await _channel.invokeListMethod<Object?>('scanVideos') ?? [];
    return rows
        .whereType<Map<Object?, Object?>>()
        .map(
          (row) => VideoTrack(
            id: row['id']! as String,
            title: row['title']! as String,
            path: row['uri']! as String,
            durationMs: row['duration'] as int? ?? 0,
            width: row['width'] as int? ?? 0,
            height: row['height'] as int? ?? 0,
          ),
        )
        .toList();
  }

  Future<Uint8List?> loadVideoThumbnail(
    String mediaUri, {
    int maxWidth = 360,
  }) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return Future.value(null);
    }
    return _channel.invokeMethod<Uint8List>('loadVideoThumbnail', {
      'uri': mediaUri,
      'maxWidth': maxWidth,
    }).catchError((_) => null);
  }

  Future<Uint8List?> loadArtwork(
    String? uri, {
    String? mediaUri,
    bool preferExactArtwork = false,
  }) {
    if (uri == null && mediaUri == null) return Future.value(null);
    final cacheKey = '${uri ?? ''}|${mediaUri ?? ''}|$preferExactArtwork';
    final cached = _artworkCache.remove(cacheKey);
    if (cached != null) {
      _artworkCache[cacheKey] = cached;
      return cached;
    }
    late final Future<Uint8List?> artwork;
    artwork = _channel
        .invokeMethod<Uint8List>('loadArtwork', {
          'uri': uri,
          'mediaUri': mediaUri,
          'preferExactArtwork': preferExactArtwork,
        })
        .catchError((Object error) {
          // A transient platform-channel failure must not poison the cache.
          if (identical(_artworkCache[cacheKey], artwork)) {
            _artworkCache.remove(cacheKey);
          }
          return null;
        });
    _artworkCache[cacheKey] = artwork;
    if (_artworkCache.length > _artworkCacheLimit) {
      _artworkCache.remove(_artworkCache.keys.first);
    }
    return artwork;
  }
}
