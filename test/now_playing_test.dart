import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulse/screens/music_screens.dart';
import 'package:pulse/services/lyrics_service.dart';
import 'package:pulse/services/music_handler.dart';
import 'package:pulse/widgets/pulse_widgets.dart';

void main() {
  testWidgets('Now Playing fits without scrolling and separates its actions', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final handler = PulseAudioHandler();
    final lyricsService = LyricsService();
    addTearDown(lyricsService.close);
    handler.mediaItem.add(
      const MediaItem(
        id: 'song-one',
        title: 'Midnight Melatonin',
        artist: 'Pulse Artist',
        duration: Duration(minutes: 3),
      ),
    );
    var queueOpened = false;
    var playerDismissed = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: pulseTheme(),
        home: Scaffold(
          body: NowPlayingScreen(
            handler: handler,
            tracks: const [],
            favorites: const {},
            onFavorite: (_) {},
            onScan: () {},
            onQueue: () => queueOpened = true,
            onCollapse: () => playerDismissed = true,
            onCast: () {},
            onTogglePlayback: () {},
            onSeek: (_) {},
            onSkipNext: () {},
            onSkipPrevious: () {},
            lyricsService: lyricsService,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(find.byType(ListView), findsNothing);
    expect(find.text('Queue'), findsOneWidget);
    expect(find.text('Lyrics'), findsOneWidget);
    expect(find.byType(PulseSeekBar), findsOneWidget);
    expect(find.byTooltip('Collapse player'), findsOneWidget);
    expect(find.byTooltip('Cast'), findsOneWidget);
    expect(find.byTooltip('Equalizer'), findsNothing);

    await tester.tap(find.text('Queue'));
    expect(queueOpened, isTrue);
    await tester.drag(find.byType(NowPlayingScreen), const Offset(0, 150));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(playerDismissed, isTrue);
  });
}
