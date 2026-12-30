import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulse/models/track.dart';
import 'package:pulse/screens/music_screens.dart';
import 'package:pulse/screens/video_screens.dart';
import 'package:pulse/services/library_store.dart';
import 'package:pulse/widgets/pulse_widgets.dart';

void main() {
  const first = Track(
    id: 'one',
    title: 'Midnight Melatonin',
    artist: 'Pulse Artist',
    path: '/music/one.mp3',
    durationMs: 125000,
  );
  const second = Track(
    id: 'two',
    title: 'Night Drive',
    artist: 'Another Artist',
    path: '/music/two.mp3',
  );

  testWidgets('empty home offers a media scan action', (tester) async {
    var scans = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: pulseTheme(),
        home: HomeScreen(
          tracks: const [],
          playlists: const [],
          onPlay: (_, _) {},
          onScan: () => scans++,
          onSearch: () {},
          onOpenSettings: () {},
          onOpenLibrary: () {},
          onOpenLiked: () {},
          onOpenVideos: () {},
          onCreatePlaylist: () {},
          onPlaylistTap: (_) {},
          onMore: (_) {},
          currentTrackId: null,
          isPlaying: false,
        ),
      ),
    );

    expect(find.text('Start with your own music'), findsOneWidget);
    expect(find.text('Pick up where you left off.'), findsNothing);
    expect(
      find.ancestor(
        of: find.byTooltip('Settings'),
        matching: find.byType(ListView),
      ),
      findsNothing,
    );
    await tester.tap(find.text('Scan device'));
    expect(scans, 1);
  });

  testWidgets('home cards play local tracks and video chip opens videos', (
    tester,
  ) async {
    Track? selected;
    var openedVideos = false;
    var openedLibrary = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: pulseTheme(),
        home: Scaffold(
          body: HomeScreen(
            tracks: const [first, second],
            playlists: const [],
            onPlay: (track, _) => selected = track,
            onScan: () {},
            onSearch: () {},
            onOpenSettings: () {},
            onOpenLibrary: () => openedLibrary = true,
            onOpenLiked: () {},
            onOpenVideos: () => openedVideos = true,
            onCreatePlaylist: () {},
            onPlaylistTap: (_) {},
            onMore: (_) {},
            currentTrackId: 'one',
            isPlaying: true,
          ),
        ),
      ),
    );

    await tester.tap(find.text('Playlists'));
    expect(openedLibrary, isTrue);
    await tester.tap(find.text('Videos'));
    expect(openedVideos, isTrue);
    final homeSongCard = find.byKey(const Key('song-card-one'));
    await tester.scrollUntilVisible(
      homeSongCard,
      100,
      scrollable: find
          .byWidgetPredicate(
            (widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down,
          )
          .first,
    );
    expect(find.text('Your music'), findsOneWidget);
    expect(homeSongCard, findsOneWidget);
    expect(
      tester.widget<Material>(homeSongCard).color,
      pulseCard,
    );
    expect(
      tester
          .widgetList<Text>(
            find.descendant(of: homeSongCard, matching: find.byType(Text)),
          )
          .map((text) => text.data)
          .toList(),
      ['Midnight Melatonin', 'Pulse Artist  •  2:05'],
    );
    expect(find.textContaining('On this device'), findsNothing);
    expect(find.byTooltip('Like song'), findsNothing);
    expect(find.byType(PulsePlayingIndicator), findsOneWidget);
    await tester.tap(homeSongCard);
    expect(selected, first);
  });

  testWidgets('search filters tracks and starts the selected result', (
    tester,
  ) async {
    Track? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: pulseTheme(),
        home: Scaffold(
          body: SearchScreen(
            tracks: const [first, second],
            onPlay: (track, _) => selected = track,
            onMore: (_) {},
            onOpenSettings: () {},
            currentTrackId: null,
            isPlaying: false,
          ),
        ),
      ),
    );

    expect(find.text('Search'), findsNothing);
    await tester.enterText(find.byType(TextField), 'midnight');
    await tester.pumpAndSettle();
    expect(find.text('Midnight Melatonin'), findsOneWidget);
    expect(find.text('Night Drive'), findsNothing);
    expect(find.byKey(const Key('song-card-one')), findsOneWidget);
    expect(find.byType(PulseTrackTile), findsNothing);
    await tester.tap(find.text('Midnight Melatonin'));
    expect(selected, first);
  });

  testWidgets('search uses compact rows when list layout is selected', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: pulseTheme(),
        home: Scaffold(
          body: SearchScreen(
            tracks: const [first],
            onPlay: (_, _) {},
            onMore: (_) {},
            onOpenSettings: () {},
            currentTrackId: null,
            isPlaying: false,
            songDisplayStyle: SongDisplayStyle.plain,
          ),
        ),
      ),
    );

    expect(find.byType(PulseTrackTile), findsOneWidget);
    expect(find.byKey(const Key('song-card-one')), findsNothing);
  });

  testWidgets('search bar stays pinned while results scroll', (tester) async {
    final tracks = List.generate(
      24,
      (index) => Track(
        id: 'track-$index',
        title: 'Track $index',
        artist: 'Artist',
        path: '/music/$index.mp3',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: pulseTheme(),
        home: Scaffold(
          body: SearchScreen(
            tracks: tracks,
            onPlay: (_, _) {},
            onMore: (_) {},
            onOpenSettings: () {},
            currentTrackId: null,
            isPlaying: false,
          ),
        ),
      ),
    );

    final searchBar = find.byType(TextField);
    final topBeforeScroll = tester.getTopLeft(searchBar).dy;
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(searchBar).dy, topBeforeScroll);
  });

  testWidgets('marquee scrolls track titles only when they overflow', (
    tester,
  ) async {
    const title = 'A very long track title that must scroll';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 120,
              child: PulseMarqueeText(
                text: title,
                style: const TextStyle(fontSize: 16),
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text(title), findsNWidgets(2));
    final translation = find.descendant(
      of: find.byType(PulseMarqueeText),
      matching: find.byType(Transform),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(
      tester.widget<Transform>(translation).transform.getTranslation().x,
      lessThan(0),
    );
  });

  testWidgets('library renders song cards and switches to playlists', (
    tester,
  ) async {
    const playlist = PulsePlaylist(
      id: 'playlist-one',
      name: 'Night drive',
      trackIds: ['one'],
    );
    Track? selected;
    PulsePlaylist? selectedPlaylist;
    StateSetter? updateLibrary;
    var showPlaylistsOnly = false;
    var selectedSort = LibrarySortOption.recent;
    await tester.pumpWidget(
      MaterialApp(
        theme: pulseTheme(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              updateLibrary = setState;
              return LibraryScreen(
                tracks: const [first, second],
                favorites: const {},
                playlists: const [playlist],
                showPlaylistsOnly: showPlaylistsOnly,
                showLiked: false,
                onToggleLiked: () {},
                onPlay: (track, _) => selected = track,
                onCreatePlaylist: () {},
                onPlaylistTap: (value) => selectedPlaylist = value,
                onMore: (_) {},
                sortOption: selectedSort,
                onSortChanged: (option) =>
                    setState(() => selectedSort = option),
                onSearch: () {},
                onOpenSettings: () {},
                currentTrackId: null,
                isPlaying: false,
              );
            },
          ),
        ),
      ),
    );

    final songCard = find.byKey(const Key('song-card-one'));
    expect(songCard, findsOneWidget);
    expect(find.text('Your Library'), findsNothing);
    expect(find.text('Recent Mixes & Audio'), findsNothing);
    expect(
      tester.getTopLeft(songCard).dy -
          tester.getBottomLeft(find.text('Library')).dy,
      lessThan(32),
    );
    expect(
      find.ancestor(
        of: find.byTooltip('Settings'),
        matching: find.byType(ListView),
      ),
      findsNothing,
    );
    await tester.tap(find.byTooltip('Library options'));
    await tester.pumpAndSettle();
    expect(find.text('Playlists'), findsNothing);
    await tester.tap(find.text('Artist (A-Z)'));
    await tester.pumpAndSettle();
    expect(selectedSort, LibrarySortOption.artist);
    expect(
      tester.getTopLeft(find.byKey(const Key('song-card-two'))).dy,
      lessThan(tester.getTopLeft(songCard).dy),
    );
    await tester.tap(songCard);
    expect(selected, first);
    updateLibrary!(() => showPlaylistsOnly = true);
    await tester.pumpAndSettle();
    expect(find.text('Night drive'), findsOneWidget);
    expect(find.byKey(const Key('song-card-one')), findsNothing);
    await tester.tap(find.text('Night drive'));
    expect(selectedPlaylist, playlist);
  });

  testWidgets('videos screen lists device videos and opens the selected item', (
    tester,
  ) async {
    const video = VideoTrack(
      id: 'video-one',
      title: 'Crimson Sessions',
      path: 'content://media/external/video/media/1',
      durationMs: 125000,
      width: 1920,
      height: 1080,
    );
    VideoTrack? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: pulseTheme(),
        home: Scaffold(
          body: VideosScreen(
            videos: const [video],
            watchProgress: null,
            onPlay: (value) => selected = value,
            onResume: (_, _) {},
            onScan: () {},
            onOpenSettings: () {},
          ),
        ),
      ),
    );

    expect(find.text('Videos'), findsOneWidget);
    expect(find.text('Crimson Sessions'), findsWidgets);
    await tester.tap(find.text('Crimson Sessions').first);
    expect(selected, video);
  });

  testWidgets('video sorting and continue watching use saved progress', (
    tester,
  ) async {
    const video = VideoTrack(
      id: 'video-one',
      title: 'Crimson Sessions',
      path: 'content://media/external/video/media/1',
      durationMs: 125000,
      width: 1920,
      height: 1080,
    );
    const secondVideo = VideoTrack(
      id: 'video-two',
      title: 'Another Session',
      path: 'content://media/external/video/media/2',
      durationMs: 90000,
      width: 1280,
      height: 720,
    );
    VideoTrack? resumed;
    Duration? resumedPosition;
    await tester.pumpWidget(
      MaterialApp(
        theme: pulseTheme(),
        home: Scaffold(
          body: VideosScreen(
            videos: const [video, secondVideo],
            watchProgress: const VideoWatchSnapshot(
              videoId: 'video-one',
              position: Duration(seconds: 42),
            ),
            onPlay: (_) {},
            onResume: (track, position) {
              resumed = track;
              resumedPosition = position;
            },
            onScan: () {},
            onOpenSettings: () {},
          ),
        ),
      ),
    );

    expect(find.text('Continue watching'), findsOneWidget);
    await tester.tap(find.byTooltip('Sort videos'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Title (A-Z)'));
    await tester.pumpAndSettle();
    // This is a layout/order test, so give the page enough vertical room
    // to build both rows instead of depending on a scroll gesture.
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('Another Session').first).dy,
      lessThan(tester.getTopLeft(find.text('Crimson Sessions').last).dy),
    );

    await tester.tap(find.byKey(const Key('continue-video-video-one')));
    expect(resumed, video);
    expect(resumedPosition, const Duration(seconds: 42));
  });

  testWidgets('video search filters the video library', (tester) async {
    const firstVideo = VideoTrack(
      id: 'video-one',
      title: 'Crimson Sessions',
      path: 'content://media/external/video/media/1',
      durationMs: 125000,
      width: 1920,
      height: 1080,
    );
    const secondVideo = VideoTrack(
      id: 'video-two',
      title: 'Another Session',
      path: 'content://media/external/video/media/2',
      durationMs: 90000,
      width: 1280,
      height: 720,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: pulseTheme(),
        home: Scaffold(
          body: VideosScreen(
            videos: const [firstVideo, secondVideo],
            watchProgress: null,
            onPlay: (_) {},
            onResume: (_, _) {},
            onScan: () {},
            onOpenSettings: () {},
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('Search videos'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'another');
    await tester.pumpAndSettle();
    expect(find.text('Another Session'), findsOneWidget);
    expect(find.text('Crimson Sessions'), findsNothing);
  });
}
