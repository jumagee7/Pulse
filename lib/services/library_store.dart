import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/track.dart';

class LibraryStore {
  static Future<void> _themeWriteQueue = Future<void>.value();
  static Future<void> _historyWriteQueue = Future<void>.value();
  static const _favoritesKey = 'pulse.favorites.v1';
  static const _playlistsKey = 'pulse.playlists.v1';
  static const _playbackKey = 'pulse.playback.v1';
  static const _listeningHistoryKey = 'pulse.listeningHistory.v1';
  static const _videoPlaybackKey = 'pulse.videoPlayback.v1';
  static const _librarySortKey = 'pulse.librarySort.v1';
  static const _songDisplayKey = 'pulse.songDisplay.v1';
  static const _equalizerKey = 'pulse.equalizer.v1';
  static const _themeKey = 'pulse.theme.v1';

  Future<Set<String>> loadFavorites() async {
    final preferences = await SharedPreferences.getInstance();
    return (preferences.getStringList(_favoritesKey) ?? []).toSet();
  }

  Future<void> saveFavorites(Set<String> ids) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setStringList(_favoritesKey, ids.toList());
  }

  Future<List<PulsePlaylist>> loadPlaylists() async {
    final preferences = await SharedPreferences.getInstance();
    final encoded = preferences.getString(_playlistsKey);
    if (encoded == null) return [];
    final decoded = jsonDecode(encoded) as List<dynamic>;
    return decoded
        .map((item) => PulsePlaylist.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  Future<void> savePlaylists(List<PulsePlaylist> playlists) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      _playlistsKey,
      jsonEncode(playlists.map((playlist) => playlist.toJson()).toList()),
    );
  }

  /// Stores a bounded, de-duplicated history of tracks that actually started
  /// playing. New plays are moved to the front so Discover can personalize
  /// recommendations without uploading listening data.
  Future<void> recordListeningTrack(Track track) async {
    // Serialize writes so rapid track changes cannot overwrite a newer play
    // with an older snapshot of the history.
    final write = _historyWriteQueue.catchError((_) {}).then((_) async {
      final preferences = await SharedPreferences.getInstance();
      final encoded = preferences.getString(_listeningHistoryKey);
      final history = <Track>[];
      if (encoded != null) {
        try {
          final decoded = jsonDecode(encoded);
          if (decoded is List) {
            for (final item in decoded) {
              if (_isTrackData(item)) {
                history.add(Track.fromJson(item as Map<String, dynamic>));
              }
            }
          }
        } catch (_) {
          // A malformed history should not block playback.
        }
      }
      // Keep play events (including repeats) so artist affinity reflects
      // listening frequency, not just the number of distinct songs.
      history.insert(0, track);
      await preferences.setString(
        _listeningHistoryKey,
        jsonEncode(history.take(100).map((item) => item.toJson()).toList()),
      );
    });
    _historyWriteQueue = write;
    await write;
  }

  Future<List<Track>> loadListeningHistory() async {
    final preferences = await SharedPreferences.getInstance();
    final encoded = preferences.getString(_listeningHistoryKey);
    if (encoded == null) return const [];
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! List) return const [];
      return decoded
          .where(_isTrackData)
          .map((item) => Track.fromJson(item as Map<String, dynamic>))
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<String?> loadLibrarySort() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getString(_librarySortKey);
  }

  Future<void> saveLibrarySort(String sortOption) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_librarySortKey, sortOption);
  }

  Future<String?> loadSongDisplayStyle() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getString(_songDisplayKey);
  }

  Future<void> saveSongDisplayStyle(String style) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_songDisplayKey, style);
  }

  Future<ThemePreferences> loadThemePreferences() async {
    final preferences = await SharedPreferences.getInstance();
    final encoded = preferences.getString(_themeKey);
    if (encoded == null) return const ThemePreferences();
    final decoded = jsonDecode(encoded);
    if (decoded is! Map<String, dynamic> ||
        decoded['accentIndex'] is! int ||
        (decoded['blackBackground'] != null &&
            decoded['blackBackground'] is! bool)) {
      throw const FormatException('Saved theme settings are invalid.');
    }
    final accentIndex = decoded['accentIndex'] as int;
    if (accentIndex < 0 || accentIndex >= ThemePreferences.colorCount) {
      throw const FormatException('Saved theme color is invalid.');
    }
    return ThemePreferences(
      accentIndex: accentIndex,
      blackBackground: decoded['blackBackground'] as bool? ?? false,
    );
  }

  Future<void> saveThemePreferences({
    required int accentIndex,
    required bool blackBackground,
  }) async {
    if (accentIndex < 0 || accentIndex >= ThemePreferences.colorCount) {
      throw ArgumentError.value(accentIndex, 'accentIndex');
    }
    final write = _themeWriteQueue.catchError((_) {}).then((_) async {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(_themeKey, jsonEncode({'accentIndex': accentIndex, 'blackBackground': blackBackground}));
    });
    _themeWriteQueue = write;
    await write;
  }

  Future<EqualizerSettings> loadEqualizerSettings() async {
    final preferences = await SharedPreferences.getInstance();
    final encoded = preferences.getString(_equalizerKey);
    if (encoded == null) return const EqualizerSettings();

    final decoded = jsonDecode(encoded);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Saved equalizer settings are invalid.');
    }
    final enabled = decoded['enabled'];
    final rawGains = decoded['gains'];
    final preset = decoded['preset'];
    if ((enabled != null && enabled is! bool) ||
        (preset != null && preset is! String) ||
        (rawGains != null && rawGains is! Map<String, dynamic>)) {
      throw const FormatException('Saved equalizer settings are invalid.');
    }
    final gains = <String, double>{};
    if (rawGains is Map<String, dynamic>) {
      for (final entry in rawGains.entries) {
        if (entry.value is! num) {
          throw const FormatException('Saved equalizer gains are invalid.');
        }
        gains[entry.key] = (entry.value as num).toDouble();
      }
    }
    return EqualizerSettings(
      enabled: enabled as bool?,
      preset: preset as String?,
      gains: Map.unmodifiable(gains),
    );
  }

  Future<void> saveEqualizerSettings({
    bool? enabled,
    String? preset,
    bool clearPreset = false,
    Map<String, double>? gains,
  }) async {
    if (gains != null && gains.values.any((gain) => !gain.isFinite)) {
      throw ArgumentError.value(gains, 'gains');
    }
    final current = await loadEqualizerSettings();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      _equalizerKey,
      jsonEncode({
        'enabled': enabled ?? current.enabled,
        'preset': clearPreset ? null : (preset ?? current.preset),
        'gains': gains ?? current.gains,
      }),
    );
  }

  Future<PlaybackSnapshot?> loadPlaybackSnapshot() async {
    final preferences = await SharedPreferences.getInstance();
    final encoded = preferences.getString(_playbackKey);
    if (encoded == null) return null;

    final decoded = jsonDecode(encoded);
    if (decoded is! Map<String, dynamic> ||
        decoded['tracks'] is! List<dynamic> ||
        decoded['currentIndex'] is! int ||
        decoded['positionMs'] is! int ||
        (decoded['shuffleEnabled'] != null &&
            decoded['shuffleEnabled'] is! bool) ||
        (decoded['repeatMode'] != null &&
            (decoded['repeatMode'] is! String ||
                !const {
                  'off',
                  'one',
                  'all',
                }.contains(decoded['repeatMode'])))) {
      throw const FormatException('Saved playback data is invalid.');
    }

    final trackData = decoded['tracks'] as List<dynamic>;
    if (trackData.any((item) => !_isTrackData(item))) {
      throw const FormatException('Saved playback tracks are invalid.');
    }
    final tracks = trackData
        .cast<Map<String, dynamic>>()
        .map(Track.fromJson)
        .toList(growable: false);
    final currentIndex = decoded['currentIndex'] as int;
    final positionMs = decoded['positionMs'] as int;
    if (tracks.isEmpty ||
        currentIndex < 0 ||
        currentIndex >= tracks.length ||
        positionMs < 0) {
      throw const FormatException('Saved playback position is invalid.');
    }
    return PlaybackSnapshot(
      tracks: tracks,
      currentIndex: currentIndex,
      position: Duration(milliseconds: positionMs),
      shuffleEnabled: decoded['shuffleEnabled'] as bool? ?? false,
      repeatMode: decoded['repeatMode'] as String? ?? 'off',
    );
  }

  Future<void> savePlaybackSnapshot({
    required List<Track> tracks,
    required int currentIndex,
    required Duration position,
    bool shuffleEnabled = false,
    String repeatMode = 'off',
  }) async {
    if (tracks.isEmpty || currentIndex < 0 || currentIndex >= tracks.length) {
      throw ArgumentError('A valid playback queue is required.');
    }
    if (!const {'off', 'one', 'all'}.contains(repeatMode)) {
      throw ArgumentError.value(repeatMode, 'repeatMode');
    }
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      _playbackKey,
      jsonEncode({
        'tracks': tracks.map((track) => track.toJson()).toList(),
        'currentIndex': currentIndex,
        'positionMs': position.inMilliseconds.clamp(0, 0x7fffffff).toInt(),
        'shuffleEnabled': shuffleEnabled,
        'repeatMode': repeatMode,
      }),
    );
  }

  Future<VideoWatchSnapshot?> loadVideoWatchSnapshot() async {
    final preferences = await SharedPreferences.getInstance();
    final encoded = preferences.getString(_videoPlaybackKey);
    if (encoded == null) return null;

    final decoded = jsonDecode(encoded);
    if (decoded is! Map<String, dynamic> ||
        decoded['videoId'] is! String ||
        decoded['positionMs'] is! int ||
        (decoded['positionMs'] as int) < 0) {
      throw const FormatException('Saved video playback data is invalid.');
    }
    return VideoWatchSnapshot(
      videoId: decoded['videoId'] as String,
      position: Duration(milliseconds: decoded['positionMs'] as int),
    );
  }

  Future<void> saveVideoWatchSnapshot({
    required VideoTrack video,
    required Duration position,
  }) async {
    if (position.isNegative) {
      throw ArgumentError.value(position, 'position');
    }
    final preferences = await SharedPreferences.getInstance();
    if (video.durationMs > 0 &&
        video.durationMs - position.inMilliseconds <= 15000) {
      await preferences.remove(_videoPlaybackKey);
      return;
    }
    await preferences.setString(
      _videoPlaybackKey,
      jsonEncode({'videoId': video.id, 'positionMs': position.inMilliseconds}),
    );
  }

  bool _isTrackData(Object? value) {
    if (value is! Map<String, dynamic>) return false;
    return value['id'] is String &&
        value['title'] is String &&
        value['artist'] is String &&
        value['path'] is String &&
        (value['durationMs'] == null || value['durationMs'] is int) &&
        (value['artworkUri'] == null || value['artworkUri'] is String);
  }
}

class EqualizerSettings {
  const EqualizerSettings({
    this.enabled,
    this.preset,
    this.gains = const {},
  });

  final bool? enabled;
  final String? preset;
  final Map<String, double> gains;
}

class ThemePreferences {
  static const colorCount = 22;

  const ThemePreferences({this.accentIndex = 9, this.blackBackground = true});

  final int accentIndex;
  final bool blackBackground;
}

class PlaybackSnapshot {
  const PlaybackSnapshot({
    required this.tracks,
    required this.currentIndex,
    required this.position,
    required this.shuffleEnabled,
    required this.repeatMode,
  });

  final List<Track> tracks;
  final int currentIndex;
  final Duration position;
  final bool shuffleEnabled;
  final String repeatMode;
}

class VideoWatchSnapshot {
  const VideoWatchSnapshot({required this.videoId, required this.position});

  final String videoId;
  final Duration position;
}
