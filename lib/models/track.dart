import 'package:audio_service/audio_service.dart';

class Track {
  const Track({
    required this.id,
    required this.title,
    required this.artist,
    required this.path,
    this.durationMs = 0,
    this.artworkUri,
    this.videoId,
    this.downloadPath,
  });

  final String id;
  final String title;
  final String artist;
  final String path;
  final int durationMs;
  final String? artworkUri;

  /// When set, this track streams from YouTube instead of a local file. The
  /// audio URL is resolved on demand so it never expires mid-queue.
  final String? videoId;

  /// Local file path for a downloaded YouTube track. When set, playback reads
  /// this file instead of resolving a stream URL.
  final String? downloadPath;

  bool get isYoutube => videoId != null;
  bool get isDownloaded => downloadPath != null;

  /// Preferred visible artwork: explicit artwork first, then the YouTube
  /// thumbnail for online tracks. Widgets still render the Pulse mark if
  /// neither source can be loaded.
  String? get displayArtworkUri {
    final explicit = artworkUri?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final id = videoId;
    return id == null ? null : 'https://i.ytimg.com/vi/$id/hqdefault.jpg';
  }

  MediaItem toMediaItem() => MediaItem(
    id: id,
    title: title,
    artist: artist,
    album: isYoutube ? 'YouTube' : 'Pulse Library',
    isPlayable: true,
    // Always provide Android's media notification with a valid artwork URI.
    // The native drawable is a dark Pulse-branded fallback, not a white
    // empty-artwork placeholder. Real track artwork takes precedence.
    artUri: Uri.parse(
      displayArtworkUri ??
          'android.resource://com.pulse.pulse/drawable/pulse_notification_artwork',
    ),
    duration: Duration(milliseconds: durationMs),
    extras: {'path': path, if (videoId != null) 'videoId': videoId},
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'path': path,
    'durationMs': durationMs,
    'artworkUri': artworkUri,
    if (videoId != null) 'videoId': videoId,
    if (downloadPath != null) 'downloadPath': downloadPath,
  };

  factory Track.fromJson(Map<String, dynamic> json) => Track(
    id: json['id'] as String,
    title: json['title'] as String,
    artist: json['artist'] as String,
    path: json['path'] as String,
    durationMs: json['durationMs'] as int? ?? 0,
    artworkUri: json['artworkUri'] as String?,
    videoId: json['videoId'] as String?,
    downloadPath: json['downloadPath'] as String?,
  );
}

class VideoTrack {
  const VideoTrack({
    required this.id,
    required this.title,
    required this.path,
    required this.durationMs,
    required this.width,
    required this.height,
  });

  final String id;
  final String title;
  final String path;
  final int durationMs;
  final int width;
  final int height;

  String get resolution => width > 0 && height > 0 ? '$width×$height' : 'VIDEO';
}

class PulsePlaylist {
  const PulsePlaylist({
    required this.id,
    required this.name,
    required this.trackIds,
  });

  final String id;
  final String name;
  final List<String> trackIds;

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'trackIds': trackIds,
  };

  factory PulsePlaylist.fromJson(Map<String, dynamic> json) => PulsePlaylist(
    id: json['id'] as String,
    name: json['name'] as String,
    trackIds: (json['trackIds'] as List<dynamic>).cast<String>(),
  );
}
