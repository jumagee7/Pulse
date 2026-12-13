import 'package:flutter_test/flutter_test.dart';
import 'package:pulse/models/track.dart';

void main() {
  test('track metadata survives library serialization', () {
    const track = Track(
      id: 'song-1',
      title: 'Neon Overdrive',
      artist: 'Pulse Collective',
      path: '/music/song-1.mp3',
      artworkUri: 'content://media/external/audio/albumart/1',
    );

    expect(Track.fromJson(track.toJson()).toJson(), track.toJson());
    expect(track.toMediaItem().id, track.id);
    expect(track.toMediaItem().extras?['path'], track.path);
    expect(track.toMediaItem().artUri?.toString(), track.artworkUri);
  });

  test('playlist preserves ordered track ids', () {
    const playlist = PulsePlaylist(
      id: 'playlist-1',
      name: 'Night drive',
      trackIds: ['song-2', 'song-1'],
    );

    expect(PulsePlaylist.fromJson(playlist.toJson()).trackIds, [
      'song-2',
      'song-1',
    ]);
  });
}
