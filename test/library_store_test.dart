import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pulse/models/track.dart';
import 'package:pulse/services/library_store.dart';

void main() {
  test(
    'playback snapshot preserves queue, duration, index, and position',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = LibraryStore();
      const tracks = [
        Track(
          id: 'one',
          title: 'First track',
          artist: 'Pulse Artist',
          path: '/music/one.mp3',
          durationMs: 125000,
        ),
        Track(
          id: 'two',
          title: 'Second track',
          artist: 'Pulse Artist',
          path: '/music/two.mp3',
          durationMs: 210000,
          artworkUri: 'https://example.com/two.jpg',
          videoId: 'youtube-two',
          downloadPath: '/downloads/two.m4a',
        ),
      ];

      await store.savePlaybackSnapshot(
        tracks: tracks,
        currentIndex: 1,
        position: const Duration(seconds: 42),
        shuffleEnabled: true,
        repeatMode: 'all',
      );
      final snapshot = await store.loadPlaybackSnapshot();

      expect(
        snapshot?.tracks.map((track) => track.toJson()).toList(),
        tracks.map((track) => track.toJson()).toList(),
      );
      expect(snapshot?.tracks[1].durationMs, 210000);
      expect(snapshot?.currentIndex, 1);
      expect(snapshot?.position, const Duration(seconds: 42));
      expect(snapshot?.shuffleEnabled, isTrue);
      expect(snapshot?.repeatMode, 'all');
    },
  );

  test('sort and equalizer settings survive reloads', () async {
    SharedPreferences.setMockInitialValues({});
    final store = LibraryStore();

    await store.saveLibrarySort('artist');
    await store.saveEqualizerSettings(
      enabled: false,
      gains: {'60.000': 3.5, '1000.000': -2.0},
    );

    expect(await store.loadLibrarySort(), 'artist');
    final equalizer = await store.loadEqualizerSettings();
    expect(equalizer.enabled, isFalse);
    expect(equalizer.gains, {'60.000': 3.5, '1000.000': -2.0});
  });

  test('theme color and background palette survive reloads', () async {
    SharedPreferences.setMockInitialValues({});
    final store = LibraryStore();

    await store.saveThemePreferences(accentIndex: 15, blackBackground: true);
    final preferences = await store.loadThemePreferences();

    expect(preferences.accentIndex, 15);
    expect(preferences.blackBackground, isTrue);
  });

  test('video watch progress resumes and clears near completion', () async {
    SharedPreferences.setMockInitialValues({});
    final store = LibraryStore();
    const video = VideoTrack(
      id: 'video-one',
      title: 'Crimson Sessions',
      path: 'content://media/external/video/media/1',
      durationMs: 125000,
      width: 1920,
      height: 1080,
    );

    await store.saveVideoWatchSnapshot(
      video: video,
      position: const Duration(seconds: 42),
    );
    final snapshot = await store.loadVideoWatchSnapshot();
    expect(snapshot?.videoId, 'video-one');
    expect(snapshot?.position, const Duration(seconds: 42));

    await store.saveVideoWatchSnapshot(
      video: video,
      position: const Duration(seconds: 115),
    );
    expect(await store.loadVideoWatchSnapshot(), isNull);
  });
}
