import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chrome_cast/flutter_chrome_cast.dart';
import 'package:video_player/video_player.dart' hide VideoTrack;
import 'package:video_thumbnail/video_thumbnail.dart';

import '../models/track.dart';
import '../services/library_store.dart';
import '../services/music_handler.dart';
import '../services/cast_service.dart';
import '../widgets/pulse_widgets.dart';

enum VideoSortOption {
  recent('Recently added'),
  oldest('Oldest added'),
  title('Title (A-Z)'),
  shortest('Shortest first'),
  longest('Longest first'),
  resolution('Resolution (highest)');

  const VideoSortOption(this.label);

  final String label;
}

class VideosScreen extends StatefulWidget {
  const VideosScreen({
    super.key,
    required this.videos,
    required this.watchProgress,
    required this.onPlay,
    required this.onResume,
    required this.onScan,
    required this.onOpenSettings,
    this.bottomContentInset = 28,
  });

  final List<VideoTrack> videos;
  final VideoWatchSnapshot? watchProgress;
  final ValueChanged<VideoTrack> onPlay;
  final void Function(VideoTrack, Duration) onResume;
  final VoidCallback onScan;
  final VoidCallback onOpenSettings;
  final double bottomContentInset;

  @override
  State<VideosScreen> createState() => _VideosScreenState();
}

class _VideosScreenState extends State<VideosScreen> {
  VideoSortOption _sortOption = VideoSortOption.recent;
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  String _query = '';
  bool _searchVisible = false;

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    final showSearch = !_searchVisible;
    setState(() {
      _searchVisible = showSearch;
      if (!showSearch) {
        _query = '';
        _searchController.clear();
      }
    });
    if (showSearch) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocusNode.requestFocus();
      });
    }
  }

  List<VideoTrack> _sortedVideos() {
    final videos = List<VideoTrack>.from(widget.videos);
    switch (_sortOption) {
      case VideoSortOption.recent:
        break;
      case VideoSortOption.oldest:
        videos.setAll(0, videos.reversed);
      case VideoSortOption.title:
        videos.sort(
          (first, second) =>
              first.title.toLowerCase().compareTo(second.title.toLowerCase()),
        );
      case VideoSortOption.shortest:
        videos.sort(
          (first, second) => first.durationMs.compareTo(second.durationMs),
        );
      case VideoSortOption.longest:
        videos.sort(
          (first, second) => second.durationMs.compareTo(first.durationMs),
        );
      case VideoSortOption.resolution:
        videos.sort(
          (first, second) => (second.width * second.height).compareTo(
            first.width * first.height,
          ),
        );
    }
    return videos;
  }

  List<VideoTrack> _searchVideos() {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return _sortedVideos();
    return _sortedVideos()
        .where(
          (video) =>
              video.title.toLowerCase().contains(query) ||
              video.resolution.toLowerCase().contains(query) ||
              video.path.toLowerCase().contains(query),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final videos = _searchVideos();
    VideoTrack? continueVideo;
    final progress = widget.watchProgress;
    if (progress != null) {
      for (final video in videos) {
        if (video.id == progress.videoId) {
          continueVideo = video;
          break;
        }
      }
    }
    return SafeArea(
      child: Column(
        children: [
          PulsePageHeader(
            title: 'Videos',
            leading: IconButton(
              tooltip: _searchVisible ? 'Close video search' : 'Search videos',
              onPressed: _toggleSearch,
              icon: Icon(
                _searchVisible ? Icons.close_rounded : Icons.search_rounded,
                color: pulseMuted,
              ),
            ),
            trailing: IconButton(
              tooltip: 'Settings',
              onPressed: widget.onOpenSettings,
              icon: const Icon(Icons.settings_outlined, color: pulseMuted),
            ),
            titleWidget: PopupMenuButton<VideoSortOption>(
              tooltip: 'Sort videos',
              onSelected: (option) => setState(() => _sortOption = option),
              itemBuilder: (context) => [
                for (final option in VideoSortOption.values)
                  PopupMenuItem<VideoSortOption>(
                    value: option,
                    child: Row(
                      children: [
                        Icon(
                          _sortOption == option
                              ? Icons.check_rounded
                              : Icons.sort_rounded,
                          color: _sortOption == option ? pulseRed : pulseMuted,
                          size: 18,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            option.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Videos',
                    style: TextStyle(
                      color: pulseText,
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                  SizedBox(width: 2),
                  Icon(Icons.expand_more_rounded, color: pulseMuted, size: 20),
                ],
              ),
            ),
          ),
          if (_searchVisible)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: TextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                onChanged: (value) => setState(() => _query = value),
                style: const TextStyle(color: pulseText, fontSize: 14),
                decoration: InputDecoration(
                  hintText: 'Search videos',
                  hintStyle: const TextStyle(color: pulseMuted),
                  prefixIcon: Icon(Icons.search_rounded, color: pulseRed),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear video search',
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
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
          Expanded(
            child: RefreshIndicator(
              color: pulseRed,
              backgroundColor: pulseSurface,
              onRefresh: () async => widget.onScan(),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  20,
                  8,
                  20,
                  widget.bottomContentInset,
                ),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _query.trim().isEmpty
                              ? '${videos.length} ${videos.length == 1 ? 'video' : 'videos'} on this device'
                              : '${videos.length} ${videos.length == 1 ? 'result' : 'results'}',
                          style: const TextStyle(
                            color: pulseMuted,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Scan device videos',
                        onPressed: widget.onScan,
                        icon: Icon(Icons.refresh_rounded, color: pulseRed),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (widget.videos.isEmpty)
                    _VideoEmpty(onScan: widget.onScan)
                  else if (videos.isEmpty)
                    _VideoNoResults(query: _query)
                  else ...[
                    const PulseSectionTitle(title: 'Continue watching'),
                    if (continueVideo != null && progress != null)
                      _ContinueWatchingCard(
                        video: continueVideo,
                        position: progress.position,
                        onTap: () =>
                            widget.onResume(continueVideo!, progress.position),
                      )
                    else
                      const _ContinueEmptyCard(),
                    const SizedBox(height: 22),
                    const PulseSectionTitle(title: 'Your videos'),
                    for (final video in videos)
                      _VideoTile(
                        video: video,
                        onTap: () => widget.onPlay(video),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ContinueWatchingCard extends StatelessWidget {
  const _ContinueWatchingCard({
    required this.video,
    required this.position,
    required this.onTap,
  });

  final VideoTrack video;
  final Duration position;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final progress = video.durationMs <= 0
        ? 0.0
        : (position.inMilliseconds / video.durationMs).clamp(0.0, 1.0);
    return Material(
      key: Key('continue-video-${video.id}'),
      color: pulseCard,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: _VideoArtwork(
                  video: video,
                  aspectRatio: 16 / 10,
                  large: true,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          video.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: pulseText,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          'Continue at ${_formatDuration(position.inMilliseconds)}',
                          style: const TextStyle(color: pulseMuted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Icon(
                    Icons.play_circle_fill_rounded,
                    color: Theme.of(context).colorScheme.primary,
                    size: 36,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  backgroundColor: pulseRaised,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContinueEmptyCard extends StatelessWidget {
  const _ContinueEmptyCard();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 17),
    decoration: BoxDecoration(
      color: pulseCard,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: pulseRaised.withValues(alpha: 0.72)),
    ),
    child: Row(
      children: [
        Icon(Icons.play_circle_outline_rounded, color: Theme.of(context).colorScheme.primary, size: 28),
        SizedBox(width: 12),
        Expanded(
          child: Text(
            'Videos you start watching will show up here.',
            style: TextStyle(color: pulseMuted, fontSize: 12),
          ),
        ),
      ],
    ),
  );
}

class _VideoTile extends StatelessWidget {
  const _VideoTile({required this.video, required this.onTap});

  final VideoTrack video;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Material(
      color: pulseSurface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Row(
          children: [
            SizedBox(
              width: 132,
              child: _VideoArtwork(
                video: video,
                aspectRatio: 16 / 10,
                large: false,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      video.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: pulseText,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${video.resolution}  •  ${_formatDuration(video.durationMs)}',
                      style: const TextStyle(color: pulseMuted, fontSize: 10),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Icon(Icons.play_arrow_rounded, color: pulseRed),
            ),
          ],
        ),
      ),
    ),
  );
}

class _VideoArtwork extends StatefulWidget {
  const _VideoArtwork({
    required this.video,
    required this.aspectRatio,
    required this.large,
  });

  final VideoTrack video;
  final double aspectRatio;
  final bool large;

  @override
  State<_VideoArtwork> createState() => _VideoArtworkState();
}

class _VideoArtworkState extends State<_VideoArtwork> {
  static final Map<String, Future<Uint8List?>> _thumbnailCache = {};

  Future<Uint8List?> _thumbnail() => _thumbnailCache.putIfAbsent(
    widget.video.id,
    () => VideoThumbnail.thumbnailData(
      video: widget.video.path,
      imageFormat: ImageFormat.JPEG,
      maxWidth: widget.large ? 720 : 360,
      quality: 78,
      timeMs: widget.video.durationMs > 0
          ? (widget.video.durationMs * 0.12).round()
          : 1000,
    ).catchError((_) => null),
  );

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: widget.aspectRatio,
    child: FutureBuilder<Uint8List?>(
      future: _thumbnail(),
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        return Stack(
          fit: StackFit.expand,
          alignment: Alignment.center,
          children: [
            if (bytes != null)
              Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true)
            else
              Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [pulseRed.withValues(alpha: 0.22), pulseSurface],
                  ),
                ),
                child: Center(
                  child: Icon(
                    Icons.movie_creation_outlined,
                    size: widget.large ? 72 : 42,
                    color: pulseRed.withValues(alpha: 0.5),
                  ),
                ),
              ),
            if (bytes != null)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.42),
                      ],
                    ),
                  ),
                ),
              ),
            Container(
              padding: EdgeInsets.all(widget.large ? 15 : 9),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.48),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.55),
                  width: 1.2,
                ),
              ),
              child: Icon(
                Icons.play_arrow_rounded,
                color: Colors.white,
                size: widget.large ? 35 : 22,
              ),
            ),
            Positioned(
              right: 9,
              bottom: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  _formatDuration(widget.video.durationMs),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class _VideoEmpty extends StatelessWidget {
  const _VideoEmpty({required this.onScan});

  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(
      color: pulseSurface,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Column(
      children: [
        Icon(Icons.video_library_outlined, color: pulseRed, size: 36),
        const SizedBox(height: 12),
        const Text(
          'No videos found yet',
          style: TextStyle(
            color: pulseText,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 7),
        const Text(
          'Pulse scans video files on your device. Allow video access, then scan again.',
          textAlign: TextAlign.center,
          style: TextStyle(color: pulseMuted, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 13),
        FilledButton.icon(
          onPressed: onScan,
          icon: const Icon(Icons.refresh),
          label: const Text('Scan device'),
        ),
      ],
    ),
  );
}

class _VideoNoResults extends StatelessWidget {
  const _VideoNoResults({required this.query});

  final String query;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(
      color: pulseSurface,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Column(
      children: [
        Icon(Icons.search_off_rounded, color: pulseRed, size: 34),
        const SizedBox(height: 12),
        const Text(
          'No matching videos',
          style: TextStyle(
            color: pulseText,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 7),
        Text(
          'Nothing matches "$query". Try another title or resolution.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: pulseMuted, fontSize: 12, height: 1.5),
        ),
      ],
    ),
  );
}

class LocalVideoPlayerScreen extends StatefulWidget {
  const LocalVideoPlayerScreen({
    super.key,
    required this.video,
    required this.videos,
    required this.handler,
    required this.onPlayVideo,
    required this.initialPosition,
    required this.onPositionChanged,
  });

  final VideoTrack video;
  final List<VideoTrack> videos;
  final PulseAudioHandler handler;
  final ValueChanged<VideoTrack> onPlayVideo;
  final Duration initialPosition;
  final ValueChanged<Duration> onPositionChanged;

  @override
  State<LocalVideoPlayerScreen> createState() => _LocalVideoPlayerScreenState();
}

class _LocalVideoPlayerScreenState extends State<LocalVideoPlayerScreen> {
  late final VideoPlayerController _controller;
  Timer? _hideControlsTimer;
  String? _error;
  bool _controlsVisible = true;
  bool _seeking = false;
  bool _fullScreen = false;
  double _seekValue = 0;
  double _lastVolume = 1;
  double _playbackSpeed = 1;
  int _lastProgressBucket = -1;
  bool _castActive = false;
  Duration _castPosition = Duration.zero;
  Timer? _castPositionTimer;

  @override
  void initState() {
    super.initState();
    // MediaStore returns content:// URIs for videos. Use the content URI
    // data source instead of misclassifying them as network URLs.
    _controller = VideoPlayerController.contentUri(
      Uri.parse(widget.video.path),
    )..addListener(_onVideoChanged);
    _initialize();
  }


  Future<void> _showCastDevices() async {
    await GoogleCastDiscoveryManager.instance.startDiscovery();
    try {
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: pulseSurface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (sheetContext) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(Icons.cast_rounded, color: pulseRed),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Play video on',
                        style: TextStyle(
                          color: pulseText,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    if (PulseCastService.instance.isConnected)
                      IconButton(
                        tooltip: 'Disconnect',
                        onPressed: () async {
                          await PulseCastService.instance.disconnect();
                          if (mounted) {
                            setState(() => _castActive = false);
                            await _controller.play();
                          }
                          if (sheetContext.mounted) Navigator.pop(sheetContext);
                        },
                        icon: const Icon(Icons.cast_connected, color: pulseMuted),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                StreamBuilder<List<GoogleCastDevice>>(
                  stream: GoogleCastDiscoveryManager.instance.devicesStream,
                  builder: (context, snapshot) {
                    final devices = snapshot.data ?? const <GoogleCastDevice>[];
                    if (devices.isEmpty) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Text(
                          'Searching for Cast devices…\nConnect your phone and TV to the same Wi-Fi.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: pulseMuted),
                        ),
                      );
                    }
                    return ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 320),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: devices.length,
                        itemBuilder: (context, index) {
                          final device = devices[index];
                          return ListTile(
                            leading: Icon(Icons.tv_rounded, color: pulseRed),
                            title: Text(device.friendlyName,
                                style: const TextStyle(color: pulseText)),
                            subtitle: Text(device.modelName ?? 'Google Cast device',
                                style: const TextStyle(color: pulseMuted)),
                            onTap: () async {
                              try {
                                await GoogleCastSessionManager.instance
                                    .startSessionWithDevice(device);
                                await PulseCastService.instance.castVideo(widget.video, widget.handler);
                                await _controller.pause();
                                if (mounted) {
                                  setState(() {
                                    _castActive = true;
                                    _castPosition = Duration.zero;
                                  });
                                  _startCastPositionUpdates();
                                  _scheduleControlsHide();
                                }
                                if (sheetContext.mounted) Navigator.pop(sheetContext);
                              } catch (error) {
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Could not cast video: $error')),
                                  );
                                }
                              }
                            },
                          );
                        },
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      await GoogleCastDiscoveryManager.instance.stopDiscovery();
    }
  }

  void _startCastPositionUpdates() {
    _castPositionTimer?.cancel();
    _castPositionTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) {
        if (!mounted || !PulseCastService.instance.isConnected) return;
        setState(() {
          _castPosition = PulseCastService.instance.position;
        });
        if (_castPosition > Duration.zero) {
          widget.onPositionChanged(_castPosition);
        }
      },
    );
  }

  Future<void> _toggleCastPlayback() async {
    final client = GoogleCastRemoteMediaClient.instance;
    if (client.mediaStatus?.playerState == CastMediaPlayerState.playing) {
      await client.pause();
    } else {
      await client.play();
    }
  }

  Future<void> _initialize() async {
    try {
      await _controller.initialize();
      if (widget.initialPosition > Duration.zero) {
        final lastPlayablePosition =
            _controller.value.duration - const Duration(milliseconds: 1);
        final position = widget.initialPosition > lastPlayablePosition
            ? lastPlayablePosition
            : widget.initialPosition;
        if (position > Duration.zero) await _controller.seekTo(position);
      }
      // Start after initialization and any resume seek. The selected
      // video should play immediately without a second tap.
      await _controller.play();
      if (mounted) {
        setState(() {});
        _scheduleControlsHide();
      }
    } on PlatformException catch (error) {
      debugPrint(
        'Pulse video initialization failed (${widget.video.id}): '
        '${error.code} ${error.message}',
      );
      if (mounted) {
        setState(
          () => _error =
              'This video could not be opened. The file may be unavailable '
              'or use an unsupported format.',
        );
      }
    } catch (error, stackTrace) {
      debugPrint(
        'Pulse video initialization failed (${widget.video.id}): $error',
      );
      debugPrintStack(stackTrace: stackTrace);
      if (mounted) {
        setState(
          () => _error =
              'This video could not be opened. Check that the file is '
              'accessible and uses a supported format.',
        );
      }
    }
  }

  void _onVideoChanged() {
    if (_controller.value.isInitialized && !_seeking) {
      final position = _controller.value.position;
      final bucket = position.inSeconds ~/ 5;
      if (position > Duration.zero && bucket != _lastProgressBucket) {
        _lastProgressBucket = bucket;
        widget.onPositionChanged(position);
      }
    }
    if (mounted && !_seeking) setState(() {});
  }

  void _scheduleControlsHide() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 4), () {
      final remotePlaying = _castActive &&
          GoogleCastRemoteMediaClient.instance.mediaStatus?.playerState ==
              CastMediaPlayerState.playing;
      if (mounted && (_controller.value.isPlaying || remotePlaying)) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) {
      _scheduleControlsHide();
    } else {
      _hideControlsTimer?.cancel();
    }
  }

  Future<void> _togglePlayback() async {
    if (_castActive) {
      await _toggleCastPlayback();
      return;
    }
    if (!_controller.value.isInitialized) return;
    if (_controller.value.isPlaying) {
      await _controller.pause();
      _hideControlsTimer?.cancel();
    } else {
      await _controller.play();
      _scheduleControlsHide();
    }
  }

  Future<void> _seekBy(Duration offset) async {
    if (_castActive) {
      final target = (_castPosition.inMilliseconds + offset.inMilliseconds)
          .clamp(0, widget.video.durationMs).toInt();
      await GoogleCastRemoteMediaClient.instance.seek(
        GoogleCastMediaSeekOption(position: Duration(milliseconds: target)),
      );
      if (mounted) setState(() => _castPosition = Duration(milliseconds: target));
      return;
    }
    if (!_controller.value.isInitialized) return;
    final target =
        (_controller.value.position.inMilliseconds + offset.inMilliseconds)
            .clamp(0, _controller.value.duration.inMilliseconds)
            .toInt();
    await _controller.seekTo(Duration(milliseconds: target));
    _scheduleControlsHide();
  }

  void _changeVideo(int offset) {
    final index = _currentVideoIndex();
    final nextIndex = index + offset;
    if (index < 0 || nextIndex < 0 || nextIndex >= widget.videos.length) {
      return;
    }
    // Stop the current decoder before opening the next route so videos
    // cannot continue playing underneath one another.
    unawaited(_controller.pause());
    widget.onPlayVideo(widget.videos[nextIndex]);
  }

  int _currentVideoIndex() =>
      widget.videos.indexWhere((video) => video.id == widget.video.id);

  void _showVideoInfo() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Video information'),
        content: Text(
          '${widget.video.title}\n${widget.video.resolution} • '
          '${_formatDuration(widget.video.durationMs)} • Local file',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleMute() async {
    final volume = _controller.value.volume;
    if (volume > 0) {
      _lastVolume = volume;
      await _controller.setVolume(0);
    } else {
      await _controller.setVolume(_lastVolume);
    }
    if (_controller.value.isPlaying) _scheduleControlsHide();
  }

  Future<void> _setPlaybackSpeed(double speed) async {
    await _controller.setPlaybackSpeed(speed);
    if (mounted) setState(() => _playbackSpeed = speed);
    if (_controller.value.isPlaying) _scheduleControlsHide();
  }

  Future<void> _toggleFullScreen() async {
    if (_fullScreen) {
      await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } else {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    if (mounted) setState(() => _fullScreen = !_fullScreen);
  }

  @override
  void dispose() {
    _hideControlsTimer?.cancel();
    _castPositionTimer?.cancel();
    if (_controller.value.isInitialized &&
        _controller.value.position > Duration.zero) {
      widget.onPositionChanged(_controller.value.position);
    }
    _controller.removeListener(_onVideoChanged);
    _controller.dispose();
    if (_fullScreen) {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final value = _controller.value;
    final duration = value.isInitialized
        ? value.duration
        : Duration(milliseconds: widget.video.durationMs);
    final position = _castActive
        ? _castPosition
        : _seeking
            ? Duration(milliseconds: _seekValue.round())
            : value.position;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: _fullScreen
          ? null
          : AppBar(
              backgroundColor: pulseBackground,
              title: const Text('Now Watching'),
              actions: [
                IconButton(
                  tooltip: _castActive ? 'Casting' : 'Cast video',
                  onPressed: _showCastDevices,
                  icon: Icon(
                    _castActive ? Icons.cast_connected : Icons.cast,
                    color: _castActive ? pulseRed : null,
                  ),
                ),
              ],
            ),
      body: Column(
        children: [
          Expanded(
            child: GestureDetector(
              onTap: _toggleControls,
              child: Stack(
                fit: StackFit.expand,
                alignment: Alignment.center,
                children: [
                  Center(
                    child: value.isInitialized
                        ? AspectRatio(
                            aspectRatio: value.aspectRatio > 0
                                ? value.aspectRatio
                                : 16 / 9,
                            child: VideoPlayer(_controller),
                          )
                        : _error == null
                        ? CircularProgressIndicator(
                            color: Theme.of(context).colorScheme.primary,
                          )
                        : Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white),
                            ),
                          ),
                  ),
                  if (value.isInitialized && value.isBuffering)
                    Center(
                      child: SizedBox(
                        width: 46,
                        height: 46,
                        child: CircularProgressIndicator(
                          strokeWidth: 3,
                          valueColor: AlwaysStoppedAnimation<Color>(pulseRed),
                        ),
                      ),
                    ),
                  if (_controlsVisible && value.isInitialized)
                    Positioned.fill(
                      child: Stack(
                        children: [
                          const Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Color(0x44000000),
                                    Color(0x00000000),
                                    Color(0x77000000),
                                  ],
                                  stops: [0, 0.48, 1],
                                ),
                              ),
                            ),
                          ),
                          if (_fullScreen)
                            Positioned(
                              top: 8,
                              left: 12,
                              right: 12,
                              child: SafeArea(
                                bottom: false,
                                child: Row(
                                  children: [
                                    _VideoActionButton(
                                      icon: Icons.arrow_back_rounded,
                                      tooltip: 'Back',
                                      onPressed: () => Navigator.pop(context),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            widget.video.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 15,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            '${widget.video.resolution} • Local file',
                                            style: TextStyle(
                                              color: Colors.white.withValues(
                                                alpha: 0.72,
                                              ),
                                              fontSize: 11,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    _VideoActionButton(
                                      icon: _castActive ? Icons.cast_connected : Icons.cast,
                                      tooltip: _castActive ? 'Casting' : 'Cast video',
                                      onPressed: _showCastDevices,
                                    ),
                                    const SizedBox(width: 8),
                                    _VideoActionButton(
                                      icon: Icons.screen_rotation_alt_rounded,
                                      tooltip: 'Rotate display',
                                      onPressed: _toggleFullScreen,
                                    ),
                                    const SizedBox(width: 8),
                                    _VideoActionButton(
                                      icon: Icons.info_outline_rounded,
                                      tooltip: 'Video information',
                                      onPressed: _showVideoInfo,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          Center(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _VideoSeekButton(
                                  icon: Icons.replay_10_rounded,
                                  tooltip: 'Rewind 10 seconds',
                                  onPressed: () =>
                                      _seekBy(const Duration(seconds: -10)),
                                ),
                                const SizedBox(width: 24),
                                SizedBox(
                                  width: MediaQuery.of(context).orientation == Orientation.portrait ? 76 : 68,
                                  height: MediaQuery.of(context).orientation == Orientation.portrait ? 76 : 68,
                                  child: FilledButton(
                                    onPressed: _castActive ? _toggleCastPlayback : _togglePlayback,
                                    style: FilledButton.styleFrom(
                                      backgroundColor: Colors.black.withValues(
                                        alpha: 0.5,
                                      ),
                                      foregroundColor: Colors.white,
                                      padding: EdgeInsets.zero,
                                      shape: const CircleBorder(),
                                    ),
                                    child: Icon(
                                      (_castActive
                                                  ? GoogleCastRemoteMediaClient.instance.mediaStatus?.playerState == CastMediaPlayerState.playing
                                                  : value.isPlaying)
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                      size: 34,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 24),
                                _VideoSeekButton(
                                  icon: Icons.forward_10_rounded,
                                  tooltip: 'Forward 10 seconds',
                                  onPressed: () =>
                                      _seekBy(const Duration(seconds: 10)),
                                ),
                              ],
                            ),
                          ),
                          Positioned(
                            left: 12,
                            right: 12,
                            bottom: 4,
                            child: SafeArea(
                              top: false,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SliderTheme(
                                    data: Theme.of(context).sliderTheme
                                        .copyWith(
                                          trackHeight: 3,
                                          thumbShape:
                                              const RoundSliderThumbShape(
                                                enabledThumbRadius: 4,
                                              ),
                                          overlayShape:
                                              const RoundSliderOverlayShape(
                                                overlayRadius: 12,
                                              ),
                                        ),
                                    child: Slider(
                                      min: 0,
                                      max: duration.inMilliseconds > 0
                                          ? duration.inMilliseconds.toDouble()
                                          : 1,
                                      value:
                                          (_seeking
                                                  ? _seekValue
                                                  : position.inMilliseconds)
                                              .clamp(
                                                0,
                                                duration.inMilliseconds > 0
                                                    ? duration.inMilliseconds
                                                    : 1,
                                              )
                                              .toDouble(),
                                      onChangeStart: (_) => setState(() {
                                        _seeking = true;
                                        _seekValue = position.inMilliseconds
                                            .toDouble();
                                      }),
                                      onChanged: (value) =>
                                          setState(() => _seekValue = value),
                                      onChangeEnd: (value) async {
                                        final target = Duration(milliseconds: value.round());
                                        if (_castActive) {
                                          await GoogleCastRemoteMediaClient.instance.seek(
                                            GoogleCastMediaSeekOption(position: target),
                                          );
                                          _castPosition = target;
                                        } else {
                                          await _controller.seekTo(target);
                                        }
                                        if (mounted) setState(() => _seeking = false);
                                        if (_castActive || _controller.value.isPlaying) {
                                          _scheduleControlsHide();
                                        }
                                      },
                                    ),
                                  ),
                                  SizedBox(
                                    height: 48,
                                    child: Row(
                                      children: [
                                        SizedBox(
                                          width: 54,
                                          child: Text(
                                            _formatDuration(
                                              position.inMilliseconds,
                                            ),
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 12,
                                              fontFeatures: [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                          ),
                                        ),
                                        Expanded(
                                          child: Center(
                                            child: SingleChildScrollView(
                                              scrollDirection: Axis.horizontal,
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  _VideoActionButton(
                                                    icon: Icons
                                                        .skip_previous_rounded,
                                                    tooltip: 'Previous video',
                                                    onPressed:
                                                        _currentVideoIndex() > 0
                                                        ? () => _changeVideo(-1)
                                                        : null,
                                                    size: 42,
                                                  ),
                                                  _VideoActionButton(
                                                    icon:
                                                        Icons.skip_next_rounded,
                                                    tooltip: 'Next video',
                                                    onPressed:
                                                        _currentVideoIndex() <
                                                            widget
                                                                    .videos
                                                                    .length -
                                                                1
                                                        ? () => _changeVideo(1)
                                                        : null,
                                                    size: 42,
                                                  ),
                                                  _VideoActionButton(
                                                    icon: Icons
                                                        .screen_rotation_alt_rounded,
                                                    tooltip: 'Rotate display',
                                                    onPressed:
                                                        _toggleFullScreen,
                                                    size: 42,
                                                  ),
                                                  _VideoActionButton(
                                                    icon: value.volume == 0
                                                        ? Icons
                                                              .volume_off_rounded
                                                        : Icons
                                                              .volume_up_rounded,
                                                    tooltip: value.volume == 0
                                                        ? 'Unmute'
                                                        : 'Mute',
                                                    onPressed: _toggleMute,
                                                    size: 42,
                                                  ),
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 5,
                                                        ),
                                                    child: Container(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 12,
                                                            vertical: 8,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        color: Colors.black
                                                            .withValues(
                                                              alpha: 0.38,
                                                            ),
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              24,
                                                            ),
                                                        border: Border.all(
                                                          color: Colors.white
                                                              .withValues(
                                                                alpha: 0.18,
                                                              ),
                                                        ),
                                                      ),
                                                      child: Text(
                                                        '${widget.video.resolution} · Local',
                                                        style: const TextStyle(
                                                          color: Colors.white,
                                                          fontSize: 11,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  PopupMenuButton<double>(
                                                    tooltip: 'Playback speed',
                                                    initialValue:
                                                        _playbackSpeed,
                                                    onSelected:
                                                        _setPlaybackSpeed,
                                                    itemBuilder: (context) => [
                                                      for (final speed
                                                          in const [
                                                            0.5,
                                                            0.75,
                                                            1.0,
                                                            1.25,
                                                            1.5,
                                                            2.0,
                                                          ])
                                                        PopupMenuItem(
                                                          value: speed,
                                                          child: Text(
                                                            '${speed.toStringAsFixed(speed % 1 == 0 ? 0 : 2)}×',
                                                          ),
                                                        ),
                                                    ],
                                                    child: Container(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 13,
                                                            vertical: 9,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        color: Colors.black
                                                            .withValues(
                                                              alpha: 0.38,
                                                            ),
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              24,
                                                            ),
                                                        border: Border.all(
                                                          color: Colors.white
                                                              .withValues(
                                                                alpha: 0.18,
                                                              ),
                                                        ),
                                                      ),
                                                      child: Text(
                                                        '${_playbackSpeed.toStringAsFixed(_playbackSpeed % 1 == 0 ? 0 : 2)}×',
                                                        style: const TextStyle(
                                                          color: Colors.white,
                                                          fontSize: 12,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  _VideoActionButton(
                                                    icon: _fullScreen
                                                        ? Icons
                                                              .fullscreen_exit_rounded
                                                        : Icons
                                                              .fullscreen_rounded,
                                                    tooltip: _fullScreen
                                                        ? 'Exit full screen'
                                                        : 'Full screen',
                                                    onPressed:
                                                        _toggleFullScreen,
                                                    size: 42,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                        SizedBox(
                                          width: 54,
                                          child: Text(
                                            _formatDuration(
                                              duration.inMilliseconds,
                                            ),
                                            textAlign: TextAlign.end,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 12,
                                              fontFeatures: [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (!_fullScreen && value.isInitialized)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 20, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.video.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: pulseText,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${widget.video.resolution}  •  ${_formatDuration(widget.video.durationMs)}  •  On this device',
                    style: const TextStyle(color: pulseMuted, fontSize: 12),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Up Next',
                          style: TextStyle(
                            color: pulseText,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Text(
                        '${widget.videos.where((video) => video.id != widget.video.id).length} videos',
                        style: const TextStyle(color: pulseMuted, fontSize: 12),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 252,
                    child: ListView.separated(
                      key: const PageStorageKey<String>('video-up-next-list'),
                      primary: false,
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: widget.videos
                          .where((video) => video.id != widget.video.id)
                          .length,
                      separatorBuilder: (_, _) => const SizedBox(height: 0),
                      itemBuilder: (context, index) {
                        final next = widget.videos
                            .where((video) => video.id != widget.video.id)
                            .elementAt(index);
                        return _VideoTile(
                          video: next,
                          onTap: () => widget.onPlayVideo(next),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _VideoSeekButton extends StatelessWidget {
  const _VideoSeekButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    iconSize: 25,
    color: Colors.white,
    style: IconButton.styleFrom(
      backgroundColor: Colors.black.withValues(alpha: 0.55),
      fixedSize: const Size(48, 48),
      shape: const CircleBorder(side: BorderSide(color: Color(0x66FFFFFF))),
    ),
    icon: Icon(icon),
  );
}

class _VideoActionButton extends StatelessWidget {
  const _VideoActionButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.size = 48,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: Icon(icon),
    iconSize: 21,
    color: Colors.white,
    disabledColor: Colors.white.withValues(alpha: 0.35),
    padding: EdgeInsets.zero,
    visualDensity: VisualDensity.compact,
    constraints: BoxConstraints.tightFor(width: size, height: size),
    style: IconButton.styleFrom(
      backgroundColor: Colors.black.withValues(alpha: 0.5),
      shape: const CircleBorder(),
    ),
  );
}

String _formatDuration(int milliseconds) {
  final totalSeconds = milliseconds ~/ 1000;
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  final minutes = (totalSeconds ~/ 60) % 60;
  final hours = totalSeconds ~/ 3600;
  return hours > 0
      ? '$hours:${minutes.toString().padLeft(2, '0')}:$seconds'
      : '$minutes:$seconds';
}
