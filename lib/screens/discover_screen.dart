import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import '../models/track.dart';
import '../services/download_store.dart';
import '../services/music_handler.dart';
import '../services/library_store.dart';
import '../services/youtube_music_recommendations.dart';
import '../services/youtube_service.dart';
import '../widgets/pulse_widgets.dart';
import 'music_screens.dart';

typedef _Mood = ({String label, String query, IconData icon});

const _moods = <_Mood>[
  (
    label: 'Fresh Hits',
    query: 'new music hits this week',
    icon: Icons.local_fire_department_rounded,
  ),
  (label: 'Afrobeats', query: 'afrobeats hits', icon: Icons.waves_rounded),
  (label: 'Chill', query: 'chill vibes music', icon: Icons.nightlight_round),
  (label: 'Hip-Hop', query: 'hip hop hits', icon: Icons.mic_rounded),
  (label: 'Pop', query: 'pop hits 2026', icon: Icons.star_rounded),
  (label: 'R&B', query: 'rnb soul mix', icon: Icons.favorite_rounded),
  (
    label: 'Workout',
    query: 'workout motivation music',
    icon: Icons.fitness_center_rounded,
  ),
  (
    label: 'Focus',
    query: 'lofi study beats',
    icon: Icons.center_focus_strong_rounded,
  ),
  (label: 'Amapiano', query: 'amapiano mix', icon: Icons.piano_rounded),
  (
    label: 'Gospel',
    query: 'gospel worship songs',
    icon: Icons.auto_stories_rounded,
  ),
  (
    label: 'Throwbacks',
    query: 'throwback classics',
    icon: Icons.replay_rounded,
  ),
  (label: 'Party', query: 'party anthems', icon: Icons.celebration_rounded),
];

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({
    super.key,
    required this.handler,
    required this.onPlay,
    required this.onOpenSettings,
    required this.currentTrackId,
    required this.isPlaying,
    required this.active,
    this.songDisplayStyle = SongDisplayStyle.cards,
    this.bottomContentInset = 28,
  });

  final PulseAudioHandler handler;
  final void Function(Track track, List<Track> queue) onPlay;
  final VoidCallback onOpenSettings;
  final String? currentTrackId;
  final bool isPlaying;
  final SongDisplayStyle songDisplayStyle;

  /// Whether the Discover tab is currently visible. The feed only starts
  /// loading once the tab is opened so the app stays quiet on launch.
  final bool active;
  final double bottomContentInset;

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  final _searchController = TextEditingController();
  final _scrollController = ScrollController();
  late final DiscoverFeed _feed = DiscoverFeed(widget.handler.youtube);
  final _libraryStore = LibraryStore();

  Timer? _personalizationDebounce;
  int _personalizationGeneration = 0;
  List<Track> _listeningHistory = const [];
  List<Track> _forYou = const [];
  List<Track> _recommended = const [];
  bool _forYouLoading = true;
  bool _recommendedLoading = true;

  Timer? _debounce;
  bool _started = false;
  int _moodIndex = 0;
  String _query = '';
  bool _searching = false;
  String? _searchError;
  List<Track> _results = const [];
  List<Track> _trending = const [];
  bool _trendingLoading = true;
  String? _feedError;
  bool _playingFeed = false;
  bool _downloadsExpanded = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    if (widget.active) unawaited(_start());
  }

  @override
  void didUpdateWidget(DiscoverScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !_started) unawaited(_start());
    if (widget.currentTrackId != oldWidget.currentTrackId &&
        widget.currentTrackId != null) {
      _personalizationDebounce?.cancel();
      _personalizationDebounce = Timer(
        const Duration(seconds: 3),
        () => unawaited(_loadPersonalized()),
      );
    }
    if (_playingFeed &&
        widget.currentTrackId != null &&
        !_feed.tracks.any((track) => track.id == widget.currentTrackId)) {
      _playingFeed = false;
      widget.handler.setQueueExtender(null);
    }
  }

  @override
  void dispose() {
    widget.handler.setQueueExtender(null);
    _debounce?.cancel();
    _personalizationDebounce?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    _started = true;
    await _loadMood(0);
    unawaited(_loadTrending());
    unawaited(_loadPersonalized());
  }

  Future<void> _loadMood(int index) async {
    setState(() {
      _moodIndex = index;
      _feedError = null;
    });
    await _feed.reset([_moods[index].query, ...DiscoverFeed.defaultSeeds]);
    await _feed.loadMore(batchSize: 8);
    if (!mounted) return;
    setState(() => _feedError = _feed.tracks.isEmpty ? _feed.error : null);
  }

  Future<void> _loadPersonalized() async {
    final generation = ++_personalizationGeneration;
    if (mounted) {
      setState(() {
        _forYouLoading = true;
        _recommendedLoading = true;
      });
    }

    final history = await _libraryStore.loadListeningHistory();
    if (!mounted || generation != _personalizationGeneration) return;
    setState(() => _listeningHistory = history);
    if (history.isEmpty) {
      setState(() {
        _forYou = const [];
        _recommended = const [];
        _forYouLoading = false;
        _recommendedLoading = false;
      });
      return;
    }

    final listenedIds = history.map((track) => track.id).toSet();
    final forYouIds = <String>{};
    final forYou = <Track>[];
    final seedVideoIds = <String>{};
    final seeds = history
        .where((track) =>
            track.videoId != null && seedVideoIds.add(track.videoId!))
        .take(3)
        .toList(growable: false);

    // Build the personal mix from several recent listening seeds, not from
    // a generic genre query. Resolve seeds in parallel to keep the shelf fast.
    final radioResults = await Future.wait(
      seeds.map((seed) async {
        final radio = YoutubeMusicRecommendations();
        try {
          return await radio.radioForVideo(seed.videoId!, limit: 10);
        } catch (_) {
          return const <Track>[];
        } finally {
          radio.close();
        }
      }),
    );
    for (final tracks in radioResults) {
      for (final track in tracks) {
        if (listenedIds.contains(track.id) ||
            !forYouIds.add(track.id) ||
            track.durationMs < 30000 ||
            track.durationMs > const Duration(minutes: 15).inMilliseconds) {
          continue;
        }
        forYou.add(track);
        if (forYou.length >= 12) break;
      }
      if (forYou.length >= 12) break;
    }

    final topArtist = _mostPlayedArtist(history);
    if (forYou.isEmpty && topArtist != null) {
      try {
        final fallback = await widget.handler.youtube.searchTracks(
          '$topArtist songs and similar artists',
          limit: 12,
        );
        for (final track in fallback) {
          if (!listenedIds.contains(track.id) && forYouIds.add(track.id)) {
            forYou.add(track);
          }
        }
      } catch (_) {}
    }

    if (!mounted || generation != _personalizationGeneration) return;
    setState(() {
      _forYou = forYou.take(12).toList(growable: false);
      _forYouLoading = false;
    });

    // A second, artist-led shelf complements the song-radio mix. It starts
    // with the listener's most-played artist and excludes tracks already
    // present in history or the For You mix.
    if (topArtist != null) {
      try {
        final results = await widget.handler.youtube.searchTracks(
          'artists and songs similar to $topArtist',
          limit: 14,
        );
        final excluded = {...listenedIds, ...forYouIds};
        final unique = <String>{};
        final recommendations = results
            .where((track) =>
                !excluded.contains(track.id) && unique.add(track.id))
            .take(10)
            .toList(growable: false);
        if (!mounted || generation != _personalizationGeneration) return;
        setState(() {
          _recommended = recommendations;
          _recommendedLoading = false;
        });
      } catch (_) {
        if (mounted && generation == _personalizationGeneration) {
          setState(() {
            _recommended = const [];
            _recommendedLoading = false;
          });
        }
      }
    } else if (mounted && generation == _personalizationGeneration) {
      setState(() {
        _recommended = const [];
        _recommendedLoading = false;
      });
    }
  }

  String? _mostPlayedArtist(List<Track> history) {
    final counts = <String, int>{};
    final displayNames = <String, String>{};
    for (final track in history.take(30)) {
      final artist = track.artist.trim();
      if (artist.isEmpty || artist.toLowerCase() == 'unknown') continue;
      final key = artist.toLowerCase();
      counts[key] = (counts[key] ?? 0) + 1;
      displayNames[key] = artist;
    }
    if (counts.isEmpty) return null;
    final key = counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
    return displayNames[key];
  }

  Future<void> _loadTrending() async {
    try {
      final trending = await widget.handler.youtube.searchTracks(
        'trending music this week',
        limit: 10,
      );
      if (!mounted) return;
      setState(() {
        _trending = trending;
        _trendingLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _trendingLoading = false);
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.extentAfter < 700) {
      unawaited(_loadMore());
    }
  }

  Future<void> _loadMore() async {
    if (_feed.loading || _feedError != null) return;
    final added = await _feed.loadMore();
    if (!mounted) return;
    if (_playingFeed && added.isNotEmpty) {
      unawaited(widget.handler.appendToQueue(added));
    }
    setState(() {
      if (added.isEmpty) _feedError = _feed.error;
    });
  }

  void _onQueryChanged(String value) {
    setState(() => _query = value);
    _debounce?.cancel();
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _results = const [];
        _searching = false;
        _searchError = null;
      });
      return;
    }
    _debounce = Timer(
      const Duration(milliseconds: 450),
      () => unawaited(_runSearch(trimmed)),
    );
  }

  Future<void> _runSearch(String query) async {
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      final results = await widget.handler.youtube.searchTracks(
        query,
        limit: 25,
      );
      if (!mounted || _query.trim() != query) return;
      setState(() {
        _results = results;
        _searching = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _searchError = 'Could not reach YouTube. Check your connection.';
        _results = const [];
      });
    }
  }

  void _playFeed() {
    if (_feed.tracks.isEmpty) return;
    _playingFeed = true;
    widget.handler.setQueueExtender(_loadMore);
    widget.onPlay(_feed.tracks.first, _feed.tracks);
  }

  void _playFrom(List<Track> queue, Track track, {required bool fromFeed}) {
    _playingFeed = fromFeed;
    widget.handler.setQueueExtender(fromFeed ? _loadMore : null);

    // A search result is a selection, not a playlist. Starting playback with
    // the full search page made the queue follow search ranking instead of
    // being generated from the exact song the listener tapped. Only curated
    // endless-feed playback should retain its prebuilt feed queue.
    final startingQueue = fromFeed ? queue : <Track>[track];
    widget.onPlay(track, startingQueue);
  }

  Future<void> _showTrackOptions(Track track) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: pulseSurface,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.play_arrow_rounded, color: pulseRed),
              title: const Text('Play now'),
              onTap: () => Navigator.pop(context, 'play'),
            ),
            ListTile(
              leading: Icon(Icons.playlist_play_rounded, color: pulseRed),
              title: const Text('Play next'),
              onTap: () => Navigator.pop(context, 'next'),
            ),
            if (track.isYoutube)
              ListTile(
                leading: Icon(
                  widget.handler.downloads.isDownloaded(track.videoId)
                      ? Icons.download_done_rounded
                      : Icons.download_rounded,
                  color: pulseRed,
                ),
                title: Text(
                  widget.handler.downloads.isDownloaded(track.videoId)
                      ? 'Remove download'
                      : 'Download',
                ),
                onTap: () => Navigator.pop(
                  context,
                  widget.handler.downloads.isDownloaded(track.videoId)
                      ? 'remove-download'
                      : 'download',
                ),
              ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'download') {
      unawaited(_download(track));
    } else if (action == 'remove-download') {
      unawaited(_removeDownload(track));
    } else if (action == 'play') {
      _playFrom(
        _currentQueue(track),
        track,
        fromFeed: _feed.tracks.contains(track),
      );
    } else if (action == 'next') {
      try {
        await widget.handler.playNext(track);
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(content: Text('"${track.title}" will play next.')),
            );
        }
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              const SnackBar(content: Text('Could not queue this track.')),
            );
        }
      }
    }
  }

  Future<void> _download(Track track) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Downloading "${track.title}"…')));
    try {
      await widget.handler.downloads.download(track);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('"${track.title}" downloaded.')));
    } catch (_) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Could not download "${track.title}".')),
        );
    }
  }

  Future<void> _removeDownload(Track track) async {
    final videoId = track.videoId;
    if (videoId == null) return;
    try {
      await widget.handler.downloads.remove(videoId);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Removed download of "${track.title}".')),
          );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text('Could not remove the download.')),
          );
      }
    }
  }

  List<Track> _currentQueue(Track track) {
    if (_query.trim().isNotEmpty && _results.isNotEmpty) return _results;
    if (_trending.contains(track)) return _trending;
    if (_forYou.contains(track)) return _forYou;
    if (_recommended.contains(track)) return _recommended;
    if (_listeningHistory.contains(track)) return _listeningHistory;
    return _feed.tracks;
  }

  @override
  Widget build(BuildContext context) {
    final searching = _query.trim().isNotEmpty;
    return SafeArea(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
            child: PulsePageHeader(
              title: 'Discover',
              leading: IconButton(
                tooltip: 'Settings',
                onPressed: widget.onOpenSettings,
                icon: const Icon(Icons.settings_outlined, color: pulseMuted),
              ),
              trailing: _downloadProgressButton(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
            child: TextField(
              controller: _searchController,
              onChanged: _onQueryChanged,
              textInputAction: TextInputAction.search,
              style: const TextStyle(color: pulseText, fontSize: 14),
              decoration: InputDecoration(
                hintText: 'Search songs, artists, albums on YouTube',
                hintStyle: const TextStyle(color: pulseMuted),
                prefixIcon: Icon(Icons.search_rounded, color: pulseRed),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          _searchController.clear();
                          _onQueryChanged('');
                        },
                        icon: const Icon(Icons.close, color: pulseMuted),
                      ),
                filled: true,
                fillColor: pulseSurface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
                isDense: true,
              ),
            ),
          ),
          Expanded(child: searching ? _searchResults() : _browse()),
        ],
      ),
          if (_downloadsExpanded && widget.handler.downloads.activeDownloads.isNotEmpty)
            Positioned(
              top: 56,
              right: 14,
              child: _activeDownloadsCard(),
            ),
        ],
      ),
    );
  }

  Widget _downloadProgressButton() => AnimatedBuilder(
    animation: widget.handler.downloads,
    builder: (context, _) {
      final tasks = widget.handler.downloads.activeDownloads;
      if (tasks.isEmpty) return const SizedBox(width: 48, height: 48);
      final progress = tasks.fold<double>(0, (sum, task) => sum + task.progress) /
          tasks.length;
      return IconButton(
        tooltip: 'Active downloads',
        onPressed: () => setState(() => _downloadsExpanded = !_downloadsExpanded),
        icon: SizedBox(
          width: 34,
          height: 34,
          child: Stack(
            alignment: Alignment.center,
            children: [
              CircularProgressIndicator(
                value: progress > 0 ? progress : null,
                strokeWidth: 2.8,
                backgroundColor: pulseRaised,
                valueColor: AlwaysStoppedAnimation<Color>(pulseRed),
              ),
              Text(
                '${tasks.length}',
                style: const TextStyle(
                  color: pulseText,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _activeDownloadsCard() => Material(
    color: pulseSurface,
    elevation: 14,
    borderRadius: BorderRadius.circular(18),
    clipBehavior: Clip.antiAlias,
    child: AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      child: SizedBox(
        width: 290,
        child: AnimatedBuilder(
          animation: widget.handler.downloads,
          builder: (context, _) {
            final tasks = widget.handler.downloads.activeDownloads;
            return Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Active downloads',
                          style: TextStyle(
                            color: pulseText,
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      Text(
                        '${tasks.length}',
                        style: const TextStyle(color: pulseMuted, fontSize: 12),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(width: 30, height: 30),
                        padding: EdgeInsets.zero,
                        onPressed: () => setState(() => _downloadsExpanded = false),
                        icon: const Icon(Icons.close_rounded, color: pulseMuted, size: 18),
                      ),
                    ],
                  ),
                  if (tasks.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('No active downloads', style: TextStyle(color: pulseMuted, fontSize: 12)),
                    )
                  else
                    for (final task in tasks)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              task.track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: pulseText, fontSize: 12, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 7),
                            Row(
                              children: [
                                Expanded(
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: LinearProgressIndicator(
                                      value: task.totalBytes == null || task.totalBytes == 0
                                          ? null
                                          : task.progress,
                                      minHeight: 5,
                                      backgroundColor: pulseRaised,
                                      valueColor: AlwaysStoppedAnimation<Color>(pulseRed),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 9),
                                Text(
                                  task.totalBytes == null || task.totalBytes == 0
                                      ? '${(task.receivedBytes / (1024 * 1024)).toStringAsFixed(1)} MB'
                                      : '${(task.progress * 100).round()}%',
                                  style: const TextStyle(color: pulseMuted, fontSize: 10, fontFeatures: [FontFeature.tabularFigures()]),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );

  Widget _searchResults() {
    if (_searching) {
      return Center(child: CircularProgressIndicator(color: pulseRed));
    }
    if (_searchError != null) {
      return _DiscoverEmpty(
        icon: Icons.cloud_off_rounded,
        title: 'Search unavailable',
        message: _searchError!,
      );
    }
    if (_results.isEmpty) {
      return _DiscoverEmpty(
        icon: Icons.manage_search_rounded,
        title: 'No results',
        message: 'Try a different song, artist, or album.',
      );
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(20, 6, 20, widget.bottomContentInset),
      children: [
        PulseSectionTitle(title: '${_results.length} results on YouTube'),
        for (var index = 0; index < _results.length; index++)
          _songEntry(
            _results[index],
            onTap: () => _playFrom(_results, _results[index], fromFeed: false),
            onMore: () => _showTrackOptions(_results[index]),
          ),
      ],
    );
  }

  Widget _browse() {
    final topArtist = _mostPlayedArtist(_listeningHistory);
    return ListView(
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(20, 4, 20, widget.bottomContentInset),
      children: [
        _forYouSection(),
        const SizedBox(height: 28),
        PulseSectionTitle(
          title: 'Trending now',
          trailing: 'This week',
        ),
        const SizedBox(height: 10),
        SizedBox(height: 326, child: _trendingShelf()),
        const SizedBox(height: 28),
        PulseSectionTitle(
          title: 'Recommended',
          trailing: topArtist == null ? 'Picked for you' : 'Artist picks',
        ),
        const SizedBox(height: 10),
        SizedBox(height: 208, child: _recommendedShelf()),
        if (_listeningHistory.isNotEmpty) ...[
          const SizedBox(height: 28),
          const PulseSectionTitle(title: 'Recently played'),
          const SizedBox(height: 10),
          SizedBox(height: 194, child: _recentlyPlayedShelf()),
        ],
        const SizedBox(height: 30),
        const PulseSectionTitle(title: 'Explore by mood'),
        const SizedBox(height: 10),
        SizedBox(
          height: 40,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: _moods.length,
            separatorBuilder: (context, index) => const SizedBox(width: 8),
            itemBuilder: (context, index) => _MoodChip(
              mood: _moods[index],
              selected: _moodIndex == index,
              onTap: () => unawaited(_loadMood(index)),
            ),
          ),
        ),
        const SizedBox(height: 18),
        PulseSectionTitle(
          title: 'Explore ${_moods[_moodIndex].label}',
          trailing: '${_feed.tracks.length} tracks',
        ),
        const SizedBox(height: 6),
        if (_feed.tracks.isEmpty && _feedError != null)
          _DiscoverEmpty(
            icon: Icons.cloud_off_rounded,
            title: 'This mix is unavailable',
            message: _feedError!,
          )
        else
          for (final track in _feed.tracks.take(6))
            _songEntry(
              track,
              onTap: () => _playFrom(_feed.tracks, track, fromFeed: true),
              onMore: () => _showTrackOptions(track),
            ),
        _feedFooter(),
        const SizedBox(height: 18),
        _endlessCard(),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _forYouSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PulseSectionTitle(
          title: 'For you',
          trailing: _listeningHistory.isEmpty
              ? 'Personalized'
              : 'Your listening',
        ),
        const SizedBox(height: 10),
        if (_forYouLoading)
          const SizedBox(
            height: 176,
            child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
          )
        else if (_forYou.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: pulseSurface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: pulseRaised),
            ),
            child: Row(
              children: [
                Icon(Icons.graphic_eq_rounded, color: pulseRed, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Your taste, your mix',
                        style: TextStyle(color: pulseText, fontWeight: FontWeight.w800),
                      ),
                      SizedBox(height: 4),
                      Text(
                        _listeningHistory.isEmpty
                            ? 'Play a few songs and Pulse will build recommendations from your listening.'
                            : 'Pulse is still finding a good match for your listening history.',
                        style: TextStyle(color: pulseMuted, fontSize: 12, height: 1.4),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          )
        else
          SizedBox(
            height: 208,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _forYou.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, index) => _TrendingCard(
                track: _forYou[index],
                isPlaying: widget.isPlaying &&
                    widget.currentTrackId == _forYou[index].id,
                onTap: () => _playFrom(
                  _forYou,
                  _forYou[index],
                  fromFeed: false,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _feedFooter() {
    if (_feedError != null && _feed.tracks.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Center(
          child: TextButton(
            onPressed: () {
              setState(() => _feedError = null);
              unawaited(_loadMore());
            },
            child: const Text('Load more'),
          ),
        ),
      );
    }
    if (_feed.tracks.isEmpty) return const SizedBox.shrink();
    return const Padding(
      padding: EdgeInsets.only(top: 18),
      child: Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      ),
    );
  }

  Widget _endlessCard() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            pulseRed.withValues(alpha: 0.9),
            pulseRed.withValues(alpha: 0.55),
            pulseSurface,
          ],
        ),
        boxShadow: [
          BoxShadow(
            color: pulseRed.withValues(alpha: 0.28),
            blurRadius: 22,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'ENDLESS MIX',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.6,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _moods[_moodIndex].label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'A never-ending, always-fresh queue that keeps loading as it plays.',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: _feed.tracks.isEmpty ? null : _playFeed,
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Play endless mix'),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Icon(
            Icons.all_inclusive_rounded,
            color: Colors.white.withValues(alpha: 0.85),
            size: 64,
          ),
        ],
      ),
    );
  }

  Widget _trendingShelf() {
    if (_trendingLoading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }
    if (_trending.isEmpty) {
      return const Center(
        child: Text(
          'Trending is unavailable right now.',
          style: TextStyle(color: pulseMuted, fontSize: 12),
        ),
      );
    }
    final chart = _trending.take(5).toList(growable: false);
    return Column(
      children: [
        if (chart.isNotEmpty)
          Expanded(
            child: ListView.separated(
              physics: const NeverScrollableScrollPhysics(),
              itemCount: chart.length,
              separatorBuilder: (_, __) => Divider(
                height: 1,
                color: pulseRaised.withValues(alpha: 0.7),
                indent: 58,
              ),
              itemBuilder: (context, index) {
                final track = chart[index];
                final playing = widget.isPlaying &&
                    widget.currentTrackId == track.id;
                return SizedBox(
                  height: 62,
                  child: InkWell(
                    onTap: () => _playFrom(_trending, track, fromFeed: false),
                    borderRadius: BorderRadius.circular(13),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 30,
                          child: Text(
                            '${index + 1}'.padLeft(2, '0'),
                            style: TextStyle(
                              color: index == 0 ? pulseRed : pulseMuted,
                              fontSize: index == 0 ? 17 : 14,
                              fontWeight: FontWeight.w800,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        PulseArtwork(
                          size: 46,
                          seed: track.id.hashCode,
                          artworkUri: track.displayArtworkUri,
                          borderRadius: 9,
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                track.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: playing ? pulseRed : pulseText,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                track.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: pulseMuted, fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Play',
                          onPressed: () => _playFrom(_trending, track, fromFeed: false),
                          icon: Icon(
                            playing ? Icons.graphic_eq_rounded : Icons.play_arrow_rounded,
                            color: pulseRed,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _recommendedShelf() {
    if (_recommendedLoading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }
    if (_recommended.isEmpty) {
      return Center(
        child: Text(
          _listeningHistory.isEmpty
              ? 'Keep listening to unlock more picks for your taste.'
              : 'No similar tracks are available right now.',
          textAlign: TextAlign.center,
          style: TextStyle(color: pulseMuted, fontSize: 12),
        ),
      );
    }
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: _recommended.length,
      separatorBuilder: (_, __) => const SizedBox(width: 12),
      itemBuilder: (context, index) => _TrendingCard(
        track: _recommended[index],
        isPlaying: widget.isPlaying &&
            widget.currentTrackId == _recommended[index].id,
        onTap: () => _playFrom(
          _recommended,
          _recommended[index],
          fromFeed: false,
        ),
      ),
    );
  }

  Widget _recentlyPlayedShelf() {
    final seen = <String>{};
    final recent = _listeningHistory
        .where((track) => seen.add(track.id))
        .take(10)
        .toList(growable: false);
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: recent.length,
      separatorBuilder: (_, __) => const SizedBox(width: 12),
      itemBuilder: (context, index) => _TrendingCard(
        track: recent[index],
        isPlaying: widget.isPlaying &&
            widget.currentTrackId == recent[index].id,
        onTap: () => _playFrom(recent, recent[index], fromFeed: false),
      ),
    );
  }

  Widget _songEntry(
    Track track, {
    required VoidCallback onTap,
    required VoidCallback onMore,
  }) {
    final isPlaying = widget.isPlaying && widget.currentTrackId == track.id;
    if (widget.songDisplayStyle == SongDisplayStyle.cards) {
      return PulseSongCard(
        track: track,
        isPlaying: isPlaying,
        onTap: onTap,
        onMore: onMore,
        downloads: widget.handler.downloads,
      );
    }
    return _DiscoverTrackTile(
      track: track,
      isPlaying: isPlaying,
      onTap: onTap,
      onMore: onMore,
      downloads: widget.handler.downloads,
    );
  }
}

class _MoodChip extends StatelessWidget {
  const _MoodChip({
    required this.mood,
    required this.selected,
    required this.onTap,
  });

  final _Mood mood;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: ChoiceChip(
      avatar: Icon(
        mood.icon,
        size: 16,
        color: selected ? Colors.white : pulseRed,
      ),
      label: Text(mood.label),
      selected: selected,
      onSelected: (_) => onTap(),
      showCheckmark: false,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      backgroundColor: pulseSurface,
      selectedColor: pulseRed,
      side: BorderSide(color: selected ? pulseRed : pulseRaised),
      labelStyle: TextStyle(
        color: selected ? Colors.white : pulseMuted,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

class _TrendingCard extends StatelessWidget {
  const _TrendingCard({
    required this.track,
    required this.isPlaying,
    required this.onTap,
  });

  final Track track;
  final bool isPlaying;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 156,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: PulseArtwork(
                    size: 156,
                    seed: track.id.hashCode,
                    artworkUri: track.artworkUri,
                    borderRadius: 16,
                  ),
                ),
                Positioned(
                  right: 8,
                  bottom: 8,
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: pulseRed,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.3),
                          blurRadius: 8,
                        ),
                      ],
                    ),
                    child: Icon(
                      isPlaying
                          ? Icons.graphic_eq_rounded
                          : Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 22,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: pulseText,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            track.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: pulseMuted, fontSize: 11),
          ),
        ],
      ),
    ),
  );
}

class _DiscoverTrackTile extends StatelessWidget {
  const _DiscoverTrackTile({
    required this.track,
    required this.isPlaying,
    required this.onTap,
    required this.onMore,
    this.downloads,
  });

  final Track track;
  final bool isPlaying;
  final VoidCallback onTap;
  final VoidCallback onMore;
  final DownloadStore? downloads;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(15),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          child: Row(
            children: [
              Stack(
                children: [
                  PulseArtwork(
                    size: 54,
                    seed: track.id.hashCode,
                    artworkUri: track.artworkUri,
                    borderRadius: 11,
                  ),
                  if (isPlaying)
                    Positioned.fill(
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.42),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: const Center(
                          child: PulsePlayingIndicator(size: 16),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: pulseText,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      track.durationMs > 0
                          ? '${track.artist}  •  ${_formatDuration(Duration(milliseconds: track.durationMs))}'
                          : track.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: pulseMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              if (downloads != null)
                PulseDownloadBadge(videoId: track.videoId, store: downloads!),
              IconButton(
                onPressed: onMore,
                tooltip: 'More options',
                icon: const Icon(Icons.more_vert, color: pulseMuted, size: 21),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _DiscoverEmpty extends StatelessWidget {
  const _DiscoverEmpty({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 12),
    child: Column(
      children: [
        Icon(icon, color: pulseRed, size: 32),
        const SizedBox(height: 12),
        Text(
          title,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: pulseText,
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(color: pulseMuted, fontSize: 12, height: 1.5),
        ),
      ],
    ),
  );
}

String _formatDuration(Duration duration) {
  final minutes = duration.inMinutes;
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}
