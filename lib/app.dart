import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models/track.dart';
import 'screens/discover_screen.dart';
import 'screens/equalizer_sheet.dart';
import 'screens/music_screens.dart';
import 'screens/video_screens.dart';
import 'services/battery_service.dart';
import 'services/cast_service.dart';
import 'widgets/cast_remote.dart';
import 'package:flutter_chrome_cast/flutter_chrome_cast.dart';
import 'services/download_store.dart';
import 'services/equalizer_service.dart';
import 'services/github_updater.dart';
import 'services/library_store.dart';
import 'services/lyrics_service.dart';
import 'services/media_catalog.dart';
import 'services/music_handler.dart';
import 'services/youtube_music_recommendations.dart';
import 'widgets/pulse_widgets.dart';
import 'widgets/pulse_splash.dart';

class PulseApp extends StatelessWidget {
  const PulseApp({super.key, required this.handler});

  final PulseAudioHandler handler;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: pulseThemePalette,
    builder: (context, _) => MaterialApp(
      title: 'Pulse',
      debugShowCheckedModeBanner: false,
      theme: pulseTheme(),
      home: Stack(
        fit: StackFit.expand,
        children: [
          _PulseAppShell(handler: handler),
          const PulseAnimatedSplash(),
        ],
      ),
    ),
  );
}

class _PulseAppShell extends StatefulWidget {
  const _PulseAppShell({required this.handler});

  final PulseAudioHandler handler;

  @override
  State<_PulseAppShell> createState() => _PulseAppShellState();
}

class _PulseAppShellState extends State<_PulseAppShell>
    with WidgetsBindingObserver {
  static const _widgetChannel = MethodChannel('com.pulse/widget');

  final _store = LibraryStore();
  final _equalizer = PulseEqualizer();
  final _mediaCatalog = MediaCatalog();
  final _lyricsService = LyricsService();
  List<Track> _tracks = [];
  List<VideoTrack> _videos = [];
  VideoWatchSnapshot? _videoWatchSnapshot;
  Set<String> _favorites = {};
  List<PulsePlaylist> _playlists = [];
  int _tab = 0;
  int _selectedNavIndex = 0;
  StreamSubscription<MediaItem?>? _mediaItemSubscription;
  StreamSubscription<PlaybackState>? _playbackStateSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<int?>? _audioSessionSubscription;
  StreamSubscription<bool>? _shuffleSubscription;
  StreamSubscription<LoopMode>? _loopModeSubscription;
  bool _loading = true;
  bool _playbackRestoreAttempted = false;
  bool _restoringPlayback = false;
  int? _equalizerRestoredSessionId;
  LibrarySortOption _sortOption = LibrarySortOption.recent;
  SongDisplayStyle _songDisplayStyle = SongDisplayStyle.cards;
  bool _showLikedOnly = false;
  bool _showPlaylistsOnly = false;
  bool _showDownloadsOnly = false;
  int _nowPlayingReturnTab = 0;
  int _onlineQueueGeneration = 0;
  final Set<int> _onlineQueueRequestsInFlight = <int>{};
  int _lastVideoPositionBucket = -1;
  String? _loadingError;
  String? _mediaAccessMessage;
  bool _playbackSaveUnavailable = false;
  int _lastWidgetPositionSecond = -1;
  MediaItem? _widgetMediaItem;
  PlaybackState? _widgetPlaybackState;
  Duration _widgetPosition = Duration.zero;
  String? _widgetArtworkUri;
  String? _widgetArtworkMediaUri;
  Future<Uint8List?>? _widgetArtworkLoad;
  Uint8List? _widgetArtwork;
  int _widgetArtworkGeneration = 0;
  bool _widgetArtworkNeedsUpdate = true;
  int _lastIndexedDownloadCount = -1;
  final List<String> _diagnosticsEvents = [];
  static const _diagnosticsStorageKey = 'pulse_diagnostics_events_v2';
  late Future<void> _diagnosticsReady;
  Future<void> _diagnosticsWriteQueue = Future<void>.value();
  void Function(FlutterErrorDetails)? _previousFlutterErrorHandler;
  bool Function(Object, StackTrace)? _previousPlatformErrorHandler;

  @override
  void initState() {
    super.initState();
    // Restore the previous process' diagnostics before startup work begins.
    _diagnosticsReady = _restoreDiagnosticEvents();
    unawaited(_diagnosticsReady);
    WidgetsBinding.instance.addObserver(this);
    _previousFlutterErrorHandler = FlutterError.onError;
    FlutterError.onError = (details) {
      _logDiagnosticEvent(
        'Flutter framework error: ${details.exception}\n'
        '${details.stack ?? 'No stack trace supplied.'}',
      );
      final previous = _previousFlutterErrorHandler;
      if (previous != null) {
        previous(details);
      } else {
        FlutterError.presentError(details);
      }
    };
    _previousPlatformErrorHandler = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stackTrace) {
      _logDiagnosticEvent('Uncaught asynchronous error: $error\n$stackTrace');
      return _previousPlatformErrorHandler?.call(error, stackTrace) ?? false;
    };
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_requestBatteryExemptionOnFirstLaunch());
    });
    pulseThemePalette.addListener(_onWidgetThemeChanged);
    widget.handler.setQueueExtender(_extendOnlineQueue);
    _lastIndexedDownloadCount = widget.handler.downloads.downloadedTracks().length;
    widget.handler.downloads.addListener(_onDownloadsChanged);
    _mediaItemSubscription = widget.handler.mediaItem.listen((item) {
      _widgetMediaItem = item;
      _lastWidgetPositionSecond = -1;
      unawaited(_updateHomeWidget());
      if (item != null && !_restoringPlayback) {
        unawaited(_persistPlaybackSnapshot());
        unawaited(_restoreEqualizerSettings());
      }
    });
    _playbackStateSubscription = widget.handler.playbackState.listen((state) {
      _widgetPlaybackState = state;
      unawaited(_updateHomeWidget());
    });
    _audioSessionSubscription = widget
        .handler
        .player
        .androidAudioSessionIdStream
        .listen((sessionId) {
          if (sessionId != null && sessionId > 0) {
            unawaited(_restoreEqualizerSettings());
          }
        });
    _positionSubscription = widget.handler.player.positionStream.listen((
      position,
    ) {
      _widgetPosition = position;
      final second = position.inSeconds;
      if (second != _lastWidgetPositionSecond) {
        _lastWidgetPositionSecond = second;
        unawaited(_updateHomeWidget());
      }
      // The audio service owns periodic playback checkpoints. The UI only
      // refreshes the widget presentation here.
    });
    _shuffleSubscription = widget.handler.player.shuffleModeEnabledStream
        .listen((_) => unawaited(_persistPlaybackSnapshot()));
    _loopModeSubscription = widget.handler.player.loopModeStream.listen(
      (_) => unawaited(_persistPlaybackSnapshot()),
    );
    _mediaCatalog.setIncomingAudioIntentHandler(_playIncomingAudioIntent);
    unawaited(_consumeIncomingAudioIntent());
    _scanMedia();
  }

  Future<void> _requestBatteryExemptionOnFirstLaunch() async {
    if (!Platform.isAndroid) return;
    try {
      final preferences = await SharedPreferences.getInstance();
      const promptKey = 'battery_exemption_prompted_v1';
      if (preferences.getBool(promptKey) == true) return;

      if (await BatteryService.isIgnoringOptimizations()) {
        await preferences.setBool(promptKey, true);
        return;
      }

      // Ask once on first launch. The user remains in control of the
      // Android system permission; the Settings screen keeps a manual route.
      final opened = await BatteryService.requestIgnoreOptimizations();
      if (opened) await preferences.setBool(promptKey, true);
    } catch (error) {
      debugPrint('Pulse could not request battery exemption: $error');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_persistPlaybackSnapshot());
    }
  }

  @override
  void dispose() {
    unawaited(_persistPlaybackSnapshot());
    WidgetsBinding.instance.removeObserver(this);
    FlutterError.onError = _previousFlutterErrorHandler;
    PlatformDispatcher.instance.onError = _previousPlatformErrorHandler;
    widget.handler.setQueueExtender(null);
    widget.handler.downloads.removeListener(_onDownloadsChanged);
    pulseThemePalette.removeListener(_onWidgetThemeChanged);
    unawaited(_mediaItemSubscription?.cancel());
    unawaited(_playbackStateSubscription?.cancel());
    unawaited(_positionSubscription?.cancel());
    unawaited(_audioSessionSubscription?.cancel());
    unawaited(_shuffleSubscription?.cancel());
    unawaited(_loopModeSubscription?.cancel());
    _lyricsService.close();
    super.dispose();
  }

  void _onDownloadsChanged() {
    final count = widget.handler.downloads.downloadedTracks().length;
    if (_lastIndexedDownloadCount < 0) {
      _lastIndexedDownloadCount = count;
      return;
    }
    if (count == _lastIndexedDownloadCount) return;
    _lastIndexedDownloadCount = count;
    // A completed download is already published to MediaStore. Refresh only
    // the audio collection: a full scan toggles the global loading state and
    // reloads saved theme preferences, which can reset the active palette.
    if (mounted) unawaited(_refreshDownloadedLibrary());
  }

  Future<void> _refreshDownloadedLibrary() async {
    try {
      final audioTracks = await _mediaCatalog.scanAudio();
      if (!mounted) return;
      setState(() {
        _tracks = audioTracks;
      });
    } on PlatformException catch (error) {
      debugPrint('Pulse could not refresh downloaded music: ${error.message}');
    }
  }

  void _onWidgetThemeChanged() => unawaited(_updateHomeWidget());

  String? _mediaItemArtworkMediaUri(MediaItem? item) =>
      item?.extras?['path'] as String?;

  Future<Uint8List?> _loadWidgetArtwork(
    String? artworkUri,
    String? mediaUri,
  ) async {
    final uri = artworkUri == null ? null : Uri.tryParse(artworkUri);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      try {
        final request = await client.getUrl(uri).timeout(
          const Duration(seconds: 8),
        );
        final response = await request.close().timeout(
          const Duration(seconds: 10),
        );
        if (response.statusCode != HttpStatus.ok) return null;
        final bytes = BytesBuilder(copy: false);
        var total = 0;
        await for (final chunk in response) {
          total += chunk.length;
          if (total > 8 * 1024 * 1024) return null;
          bytes.add(chunk);
        }
        final result = bytes.takeBytes();
        return result.isEmpty ? null : result;
      } catch (error) {
        debugPrint('Pulse could not download online artwork: $error');
        return null;
      } finally {
        client.close(force: true);
      }
    }

    // Native lookup checks artwork embedded in this exact audio file first,
    // then MediaStore's album-art fallback and its media thumbnail.
    return _mediaCatalog.loadArtwork(
      artworkUri,
      mediaUri: mediaUri,
      preferExactArtwork: false,
    );
  }

  Future<void> _updateHomeWidget() async {
    if (!Platform.isAndroid) return;

    final item = _widgetMediaItem;
    final itemId = item?.id;
    final artworkUri = item?.artUri?.toString();
    final mediaUri = _mediaItemArtworkMediaUri(item);
    if (artworkUri != _widgetArtworkUri || mediaUri != _widgetArtworkMediaUri) {
      _widgetArtworkUri = artworkUri;
      _widgetArtworkMediaUri = mediaUri;
      _widgetArtworkGeneration++;
      _widgetArtwork = null;
      _widgetArtworkNeedsUpdate = true;
      _widgetArtworkLoad = artworkUri == null && mediaUri == null
          ? null
          : _loadWidgetArtwork(artworkUri, mediaUri);
    }

    final artworkGeneration = _widgetArtworkGeneration;
    final artworkLoad = _widgetArtworkLoad;
    if (artworkLoad != null) {
      try {
        final artwork = await artworkLoad;
        if (_widgetArtworkGeneration != artworkGeneration ||
            _widgetMediaItem?.id != itemId ||
            _widgetMediaItem?.artUri?.toString() != artworkUri ||
            _mediaItemArtworkMediaUri(_widgetMediaItem) != mediaUri) {
          return;
        }
        _widgetArtwork = artwork;
        _widgetArtworkLoad = null;
        _widgetArtworkNeedsUpdate = true;
      } on PlatformException catch (error) {
        if (_widgetArtworkGeneration != artworkGeneration ||
            _widgetMediaItem?.id != itemId ||
            _widgetMediaItem?.artUri?.toString() != artworkUri ||
            _mediaItemArtworkMediaUri(_widgetMediaItem) != mediaUri) {
          return;
        }
        debugPrint(
          'Pulse could not load artwork for the home-screen widget: '
          '${error.message}',
        );
        _widgetArtwork = null;
        _widgetArtworkLoad = null;
        _widgetArtworkNeedsUpdate = true;
      }
    }
    if (_widgetArtworkGeneration != artworkGeneration ||
        _widgetMediaItem?.id != itemId ||
        _widgetMediaItem?.artUri?.toString() != artworkUri ||
        _mediaItemArtworkMediaUri(_widgetMediaItem) != mediaUri) {
      return;
    }

    final playbackState = _widgetPlaybackState;
    final repeatMode = switch (playbackState?.repeatMode) {
      AudioServiceRepeatMode.one => 1,
      AudioServiceRepeatMode.all || AudioServiceRepeatMode.group => 2,
      _ => 0,
    };
    try {
      await _widgetChannel.invokeMethod<void>('update', {
        'title': item?.title ?? '',
        'artist': item?.artist ?? '',
        'artworkUri': artworkUri,
        'artwork': _widgetArtworkNeedsUpdate ? _widgetArtwork : null,
        'artworkChanged': _widgetArtworkNeedsUpdate,
        'playing': playbackState?.playing ?? false,
        'shuffle':
            playbackState?.shuffleMode == AudioServiceShuffleMode.all ||
            playbackState?.shuffleMode == AudioServiceShuffleMode.group,
        'repeat': repeatMode,
        'position': _widgetPosition.inMilliseconds,
        'duration': item?.duration?.inMilliseconds ?? 0,
        'accent': pulseRed.toARGB32(),
      });
      if (_widgetArtworkGeneration == artworkGeneration &&
          _widgetMediaItem?.id == itemId) {
        _widgetArtworkNeedsUpdate = false;
      }
    } on PlatformException catch (error) {
      debugPrint(
        'Pulse could not update the home-screen widget: ${error.message}',
      );
    } on MissingPluginException catch (error) {
      debugPrint('Pulse widget bridge is unavailable: ${error.message}');
    }
  }

  Future<void> _scanMedia() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _loadingError = null;
      });
    }
    try {
      final sdkInt = await _mediaCatalog.androidSdkInt;
      var hasAudioAccess = false;
      var hasVideoAccess = false;
      if (sdkInt >= 33) {
        final permissions = await [
          Permission.audio,
          Permission.videos,
        ].request();
        final audioStatus = permissions[Permission.audio];
        final videoStatus = permissions[Permission.videos];
        hasAudioAccess = audioStatus?.isGranted ?? false;
        hasVideoAccess =
            videoStatus?.isGranted == true || videoStatus?.isLimited == true;
      } else if (sdkInt > 0) {
        final status = await Permission.storage.request();
        hasAudioAccess = status.isGranted;
        hasVideoAccess = status.isGranted;
      }

      final values = await Future.wait<Object?>([
        if (hasAudioAccess)
          _mediaCatalog.scanAudio()
        else
          Future.value(<Track>[]),
        if (hasVideoAccess)
          _mediaCatalog.scanVideos()
        else
          Future.value(<VideoTrack>[]),
        _store.loadFavorites(),
        _store.loadPlaylists(),
        _store.loadLibrarySort(),
        _store.loadThemePreferences(),
        _store.loadVideoWatchSnapshot(),
        _store.loadSongDisplayStyle(),
      ]);
      if (!mounted) return;
      final sortOption = _librarySortOptionFrom(values[4] as String?);
      final themePreferences = values[5] as ThemePreferences;
      final videoWatchSnapshot = values[6] as VideoWatchSnapshot?;
      final songDisplayStyle = _songDisplayStyleFrom(values[7] as String?);
      pulseThemePalette.update(
        accentIndex: themePreferences.accentIndex,
        blackBackground: themePreferences.blackBackground,
      );
      setState(() {
        _tracks = values[0] as List<Track>;
        _videos = values[1] as List<VideoTrack>;
        _videoWatchSnapshot = videoWatchSnapshot;
        _favorites = values[2] as Set<String>;
        _playlists = values[3] as List<PulsePlaylist>;
        _sortOption = sortOption;
        _songDisplayStyle = songDisplayStyle;
        _loading = false;
        _loadingError = null;
        _mediaAccessMessage = sdkInt == 0
            ? 'Device media scanning is available on Android.'
            : !hasAudioAccess && !hasVideoAccess
            ? 'Allow media access so Pulse can scan music and videos on your device.'
            : !hasAudioAccess
            ? 'Allow audio access to scan music on your device.'
            : !hasVideoAccess
            ? 'Allow video access to show your videos.'
            : null;
      });
      if (hasAudioAccess && !_playbackRestoreAttempted) {
        _playbackRestoreAttempted = true;
        await _restoreLastPlayback();
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingError = error.message ?? 'Pulse could not scan device media.';
      });
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingError =
            'Pulse could not read saved library, playback, or video progress data: ${error.message}';
      });
    } catch (error, stackTrace) {
      _logDiagnosticEvent('startup library scan failed: $error\\n$stackTrace');
      debugPrint('Pulse startup scan failed: $error\\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingError =
            'Pulse could not finish loading your library. Check media permissions and try again.';
      });
    }
  }

  Future<void> _restoreLastPlayback() async {
    if (widget.handler.queuedTracks.isNotEmpty) return;
    PlaybackSnapshot? snapshot;
    try {
      snapshot = await _store.loadPlaybackSnapshot();
    } catch (error) {
      debugPrint('Pulse could not restore the saved playback queue: $error');
      return;
    }
    if (snapshot == null) return;

    final availableTracks = {for (final track in _tracks) track.id: track};
    final restoredTracks = <Track>[];
    for (final savedTrack in snapshot.tracks) {
      final availableTrack = availableTracks[savedTrack.id];
      if (availableTrack == null) {
        // Online queue entries are not part of the device MediaStore scan.
        // Keep their stable YouTube identity so the audio service can resolve
        // a fresh stream URL when playback is resumed.
        if (savedTrack.videoId != null) {
          final savedDownload = savedTrack.downloadPath;
          restoredTracks.add(
            Track(
              id: savedTrack.id,
              title: savedTrack.title,
              artist: savedTrack.artist,
              path: savedTrack.path,
              durationMs: savedTrack.durationMs,
              artworkUri: savedTrack.artworkUri,
              videoId: savedTrack.videoId,
              downloadPath: savedDownload != null &&
                      File(savedDownload).existsSync()
                  ? savedDownload
                  : null,
            ),
          );
        }
        continue;
      }
      final savedDownload = savedTrack.downloadPath;
      restoredTracks.add(
        Track(
          id: availableTrack.id,
          title: availableTrack.title,
          artist: availableTrack.artist,
          path: availableTrack.path,
          durationMs: availableTrack.durationMs > 0
              ? availableTrack.durationMs
              : savedTrack.durationMs,
          artworkUri: availableTrack.artworkUri ?? savedTrack.artworkUri,
          videoId: availableTrack.videoId ?? savedTrack.videoId,
          downloadPath: availableTrack.downloadPath ??
              (savedDownload != null && File(savedDownload).existsSync()
                  ? savedDownload
                  : null),
        ),
      );
    }

    final currentTrackId = snapshot.tracks[snapshot.currentIndex].id;
    final currentIndex = restoredTracks.indexWhere(
      (track) => track.id == currentTrackId,
    );
    if (currentIndex < 0) return;
    final durationMs = restoredTracks[currentIndex].durationMs;
    final position =
        durationMs > 0 && snapshot.position.inMilliseconds >= durationMs
        ? Duration(milliseconds: durationMs - 1)
        : snapshot.position;

    _restoringPlayback = true;
    try {
      await widget.handler.restoreTracks(
        restoredTracks,
        currentIndex,
        initialPosition: position,
        shuffleEnabled: snapshot.shuffleEnabled,
        loopMode: switch (snapshot.repeatMode) {
          'one' => LoopMode.one,
          'all' => LoopMode.all,
          _ => LoopMode.off,
        },
      );
      unawaited(_restoreEqualizerSettings());
    } on PlayerException catch (error) {
      _showMessage('Could not restore the last track: ${error.message}');
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not restore the last track.');
    } catch (error, stackTrace) {
      debugPrint('Pulse playback restore failed: $error\\n$stackTrace');
      _showMessage('Could not restore the previous playback session.');
    } finally {
      _restoringPlayback = false;
    }
  }

  Future<void> _restoreEqualizerSettings() async {
    final audioSessionId = widget.handler.player.androidAudioSessionId;
    if (!widget.handler.equalizerSupported ||
        widget.handler.player.currentIndex == null ||
        audioSessionId == null ||
        audioSessionId <= 0 ||
        _equalizerRestoredSessionId == audioSessionId) {
      return;
    }
    _equalizerRestoredSessionId = audioSessionId;
    try {
      final settings = await _store.loadEqualizerSettings();
      if (settings.enabled == null && settings.gains.isEmpty) return;
      final parameters = await _equalizer.getParameters(audioSessionId);
      for (final band in parameters.bands) {
        final savedGain =
            settings.gains[band.centerFrequency.toStringAsFixed(3)];
        if (savedGain == null) continue;
        await _equalizer.setBandGain(
          audioSessionId: audioSessionId,
          bandIndex: band.index,
          gain: savedGain
              .clamp(parameters.minDecibels, parameters.maxDecibels)
              .toDouble(),
        );
      }
      if (settings.enabled != null) {
        await _equalizer.setEnabled(audioSessionId, settings.enabled!);
      }
    } on FormatException catch (error) {
      _showMessage('Saved equalizer settings are invalid: ${error.message}');
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not restore equalizer settings.');
    } on PlayerException catch (error) {
      _showMessage(error.message ?? 'Could not restore equalizer settings.');
    }
  }

  Future<void> _persistPlaybackSnapshot() async {
    if (_restoringPlayback) return;
    try {
      await widget.handler.persistPlaybackSession();
      _playbackSaveUnavailable = false;
    } catch (error) {
      if (!_playbackSaveUnavailable) {
        debugPrint('Pulse could not save playback progress: $error');
        _playbackSaveUnavailable = true;
      }
    }
  }

  LibrarySortOption _librarySortOptionFrom(String? value) {
    if (value == null) return LibrarySortOption.recent;
    for (final option in LibrarySortOption.values) {
      if (option.name == value) return option;
    }
    throw const FormatException('Saved library sort option is invalid.');
  }

  Future<void> _setSortOption(LibrarySortOption option) async {
    setState(() => _sortOption = option);
    try {
      await _store.saveLibrarySort(option.name);
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not save library sort settings.');
    }
  }

  SongDisplayStyle _songDisplayStyleFrom(String? value) {
    if (value == null) return SongDisplayStyle.cards;
    for (final style in SongDisplayStyle.values) {
      if (style.name == value) return style;
    }
    throw const FormatException('Saved song display style is invalid.');
  }

  Future<void> _setSongDisplayStyle(SongDisplayStyle style) async {
    setState(() => _songDisplayStyle = style);
    try {
      await _store.saveSongDisplayStyle(style.name);
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not save song display settings.');
    }
  }

  Future<void> _extendOnlineQueue() async {
    final generation = _onlineQueueGeneration;
    if (!_onlineQueueRequestsInFlight.add(generation)) return;

    try {
      final queued = widget.handler.queuedTracks;
      final index = widget.handler.currentIndex;
      if (index == null || index < 0 || index >= queued.length) return;
      final current = queued[index];
      final videoId = current.videoId;
      if (videoId == null) return;

      final existingIds = queued.map((track) => track.id).toSet();
      final additions = <Track>[];

      // Normalize collaboration credits so "Artist", "Artist x Guest",
      // and "Artist feat. Guest" share the same artist identity.
      Set<String> artistTokens(String raw) {
        final normalized = raw
            .toLowerCase()
            .replaceAll(RegExp(r'\b(feat\.?|ft\.?|featuring|with)\b'), ',')
            .replaceAll(RegExp(r'\s+(x|&|and)\s+'), ',')
            .replaceAll(RegExp(r'[,;/|]+'), ' ');
        return normalized
            .split(RegExp(r'[^a-z0-9]+'))
            .where((token) =>
                token.length >= 3 &&
                !const {
                  'the',
                  'official',
                  'audio',
                  'video',
                  'music',
                  'youtube',
                }.contains(token))
            .toSet();
      }

      final seedArtistTokens = artistTokens(current.artist);
      final queuedArtistTokens = <String>{...seedArtistTokens};
      for (final track in queued) {
        queuedArtistTokens.addAll(artistTokens(track.artist));
      }

      void accept(Track candidate) {
        final duration = candidate.durationMs;
        final candidateArtistTokens = artistTokens(candidate.artist);
        final overlapsSeedArtist = candidateArtistTokens.any(
          seedArtistTokens.contains,
        );
        final overlapsExistingArtists = candidateArtistTokens.any(
          queuedArtistTokens.contains,
        );
        if (existingIds.contains(candidate.id) ||
            additions.any((track) => track.id == candidate.id) ||
            duration < 45000 ||
            duration > const Duration(minutes: 15).inMilliseconds ||
            candidateArtistTokens.isEmpty ||
            overlapsSeedArtist ||
            overlapsExistingArtists) {
          return;
        }
        additions.add(candidate);
        queuedArtistTokens.addAll(candidateArtistTokens);
      }

      // Radio-only recommendations: never fill an online radio queue with
      // ordinary search results. Follow YouTube Music automix pages and keep
      // only distinct artists so one act and its collaborations cannot flood
      // the generated queue.
      final radio = YoutubeMusicRecommendations();
      List<Track> recommendations = const [];
      try {
        recommendations = await radio.radioForVideo(videoId, limit: 40);
        for (final candidate in recommendations) {
          accept(candidate);
          if (additions.length >= 10) break;
        }
      } catch (error) {
        _logDiagnosticEvent(
          'track radio failed for "${current.title}" by "${current.artist}": $error',
        );
      } finally {
        radio.close();
      }

      final latestQueue = widget.handler.queuedTracks;
      final latestIndex = widget.handler.currentIndex;
      final stillOnSeed = latestIndex != null &&
          latestIndex >= 0 &&
          latestIndex < latestQueue.length &&
          latestQueue[latestIndex].id == current.id;
      if (additions.isNotEmpty &&
          mounted &&
          generation == _onlineQueueGeneration &&
          stillOnSeed) {
        await widget.handler.appendToQueue(additions);
        _logDiagnosticEvent(
          'song radio for "${current.title}" returned '
          '${recommendations.length} candidates; added ${additions.length} '
          'distinct-artist tracks',
        );
      } else if (generation == _onlineQueueGeneration &&
          recommendations.isNotEmpty &&
          additions.isEmpty) {
        _logDiagnosticEvent(
          'song radio for "${current.title}" found no candidates after '
          'duplicate, duration, and artist-diversity filtering',
        );
      }
    } catch (error) {
      _logDiagnosticEvent('song radio queue extension failed: $error');
    } finally {
      _onlineQueueRequestsInFlight.remove(generation);
    }
  }

  Future<void> _playTrack(Track track, List<Track> queue) async {
    final generation = ++_onlineQueueGeneration;
    try {
      await _requestNotificationPermission();
      final sourceQueue = queue.isEmpty ? <Track>[track] : queue;
      final selectedIndex = sourceQueue.indexWhere(
        (candidate) => candidate.id == track.id,
      );

      // A direct selection starts a fresh queue at the selected track.
      // Discard everything before it; retain only the selected track and
      // tracks that follow it in the source list.
      final actualQueue = selectedIndex < 0
          ? <Track>[track, ...sourceQueue]
          : <Track>[track, ...sourceQueue.skip(selectedIndex + 1)];

      // A one-track queue means the listener selected an individual song.
      // In that case Pulse owns queue generation and must restore its radio
      // extender (Discover may previously have installed its endless-feed
      // extender or cleared the callback). Curated feed playback keeps its
      // feed-specific extender.
      final isSingleSongRadio =
          actualQueue.length == 1 && track.videoId != null;
      if (isSingleSongRadio) {
        widget.handler.setQueueExtender(_extendOnlineQueue);
      }

      await widget.handler.playTracks(actualQueue, 0);
      // Start building song radio immediately after playback begins. The
      // recommendation request runs in the background and never delays audio.
      if (isSingleSongRadio &&
          mounted &&
          generation == _onlineQueueGeneration) {
        unawaited(_extendOnlineQueue());
      }
    } on PlayerException catch (error) {
      _logDiagnosticEvent(
        'play "${track.id}" failed: code=${error.code} '
        'index=${error.index} ${error.message}',
      );
      _showMessage('Could not play "${track.title}": ${error.message}');
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Playback could not be started.');
    }
  }

  Future<void> _requestNotificationPermission() async {
    if (!Platform.isAndroid) return;
    var status = await Permission.notification.status;
    if (status.isGranted) return;
    if (!status.isPermanentlyDenied) {
      status = await Permission.notification.request();
    }
    if (!status.isGranted && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text(
              'Playback works, but Android has blocked Pulse notifications.',
            ),
            action: SnackBarAction(
              label: 'Settings',
              onPressed: () => openAppSettings(),
            ),
          ),
        );
    }
  }

  Future<void> _toggleFavorite(String id) async {
    final updated = Set<String>.from(_favorites);
    if (!updated.add(id)) updated.remove(id);
    try {
      await _store.saveFavorites(updated);
      if (mounted) setState(() => _favorites = updated);
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not save your liked songs.');
    }
  }

  Future<void> _playVideo(VideoTrack video) =>
      _openVideo(video, initialPosition: Duration.zero);

  Future<void> _resumeVideo(VideoTrack video, Duration position) =>
      _openVideo(video, initialPosition: position);

  Future<void> _openVideo(
    VideoTrack video, {
    required Duration initialPosition,
  }) async {
    _lastVideoPositionBucket = -1;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => LocalVideoPlayerScreen(
          video: video,
          videos: _videos,
          handler: widget.handler,
          onPlayVideo: _playVideo,
          initialPosition: initialPosition,
          onPositionChanged: (position) =>
              _updateVideoProgress(video, position),
        ),
      ),
    );
  }

  void _updateVideoProgress(VideoTrack video, Duration position) {
    if (position <= Duration.zero) return;
    final bucket = position.inSeconds ~/ 5;
    if (bucket == _lastVideoPositionBucket) return;
    _lastVideoPositionBucket = bucket;
    final completed =
        video.durationMs > 0 &&
        video.durationMs - position.inMilliseconds <= 15000;
    if (mounted) {
      setState(() {
        _videoWatchSnapshot = completed
            ? null
            : VideoWatchSnapshot(videoId: video.id, position: position);
      });
    }
    unawaited(_saveVideoProgress(video, position));
  }

  Future<void> _saveVideoProgress(VideoTrack video, Duration position) async {
    try {
      await _store.saveVideoWatchSnapshot(video: video, position: position);
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not save video progress.');
    }
  }

  Future<void> _createPlaylist() async {
    await _createPlaylistAndReturn();
  }

  Future<PulsePlaylist?> _createPlaylistAndReturn() async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => const _CreatePlaylistDialog(),
    );
    if (!mounted || name == null) return null;
    final playlist = PulsePlaylist(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name,
      trackIds: const [],
    );
    final updated = [playlist, ..._playlists];
    try {
      await _store.savePlaylists(updated);
      if (mounted) {
        setState(() => _playlists = updated);
        _showMessage('Playlist "$name" created.');
      }
      return playlist;
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not save the playlist.');
      return null;
    }
  }

  Future<void> _addToPlaylist(Track track) async {
    if (_playlists.isEmpty) {
      final created = await _createPlaylistAndReturn();
      if (created == null || !mounted) return;
      await _appendToPlaylist(track, created);
      return;
    }
    final selection = await showModalBottomSheet<Object>(
      context: context,
      backgroundColor: pulseSurface,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(18),
          children: [
            const Text(
              'Add to playlist',
              style: TextStyle(
                color: pulseText,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 12),
            for (final playlist in _playlists)
              ListTile(
                leading: Icon(Icons.queue_music, color: pulseRed),
                title: Text(playlist.name),
                subtitle: Text('${playlist.trackIds.length} tracks'),
                onTap: () => Navigator.pop(context, playlist),
              ),
            ListTile(
              leading: Icon(Icons.add, color: pulseRed),
              title: const Text('Create playlist'),
              onTap: () => Navigator.pop(context, 'create'),
            ),
          ],
        ),
      ),
    );
    final selected = selection == 'create'
        ? await _createPlaylistAndReturn()
        : selection is PulsePlaylist
        ? selection
        : null;
    if (selected == null || !mounted) return;
    await _appendToPlaylist(track, selected);
  }

  Future<void> _appendToPlaylist(Track track, PulsePlaylist playlist) async {
    final index = _playlists.indexWhere((item) => item.id == playlist.id);
    if (index < 0) return;
    final updated = [..._playlists];
    final current = updated[index];
    if (current.trackIds.contains(track.id)) {
      _showMessage('Already in "${current.name}".');
      return;
    }
    updated[index] = PulsePlaylist(
      id: current.id,
      name: current.name,
      trackIds: [...current.trackIds, track.id],
    );
    try {
      await _store.savePlaylists(updated);
      if (mounted) {
        setState(() => _playlists = updated);
        _showMessage('Added to "${current.name}".');
      }
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not update the playlist.');
    }
  }

  Future<void> _showCastDevices() async {
    final currentItem = widget.handler.mediaItem.value;
    if (currentItem == null) {
      _showMessage('Play a song before casting.');
      return;
    }
    Track? currentTrack;
    for (final track in widget.handler.queuedTracks) {
      if (track.id == currentItem.id) {
        currentTrack = track;
        break;
      }
    }
    if (currentTrack == null) {
      for (final track in _tracks) {
        if (track.id == currentItem.id) {
          currentTrack = track;
          break;
        }
      }
    }
    if (currentTrack == null) {
      _showMessage('This track is not available to cast.');
      return;
    }

    final selectedTrack = currentTrack;
    await GoogleCastDiscoveryManager.instance.startDiscovery();
    try {
      await showModalBottomSheet<void>(
      context: context,
      backgroundColor: pulseSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: pulseMuted.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Icon(Icons.cast_rounded, color: pulseRed),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Cast to a device',
                      style: TextStyle(
                        color: pulseText,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Disconnect',
                    onPressed: () async {
                      await PulseCastService.instance.disconnect();
                      if (sheetContext.mounted) Navigator.pop(sheetContext);
                      if (mounted) _showMessage('Disconnected from Cast device.');
                    },
                    icon: const Icon(Icons.cast_connected, color: pulseMuted),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (PulseCastService.instance.isConnected) ...[
                CastRemote(handler: widget.handler),
                const SizedBox(height: 12),
              ],
              StreamBuilder<List<GoogleCastDevice>>(
                stream: GoogleCastDiscoveryManager.instance.devicesStream,
                builder: (context, snapshot) {
                  final devices = snapshot.data ?? const <GoogleCastDevice>[];
                  if (devices.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Column(
                        children: [
                          Icon(Icons.wifi_tethering_rounded, color: pulseMuted, size: 30),
                          SizedBox(height: 10),
                          Text(
                            'Searching for Cast devices…',
                            style: TextStyle(color: pulseMuted),
                          ),
                          SizedBox(height: 5),
                          Text(
                            'Connect your phone and TV to the same Wi-Fi.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: pulseMuted, fontSize: 12),
                          ),
                        ],
                      ),
                    );
                  }
                  return ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 360),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: devices.length,
                      separatorBuilder: (_, __) => Divider(
                        color: Colors.white.withValues(alpha: 0.06),
                        height: 1,
                      ),
                      itemBuilder: (context, index) {
                        final device = devices[index];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            backgroundColor: pulseRaised,
                            child: Icon(Icons.tv_rounded, color: pulseRed),
                          ),
                          title: Text(
                            device.friendlyName,
                            style: const TextStyle(color: pulseText, fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            device.modelName ?? 'Google Cast device',
                            style: const TextStyle(color: pulseMuted, fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right, color: pulseMuted),
                          onTap: () async {
                            try {
                              final resumeAt = widget.handler.player.position;
                              await GoogleCastSessionManager.instance.startSessionWithDevice(device);
                              final queue = widget.handler.queuedTracks;
                              final queueIndex = widget.handler.currentIndex ??
                                  queue.indexWhere((track) => track.id == selectedTrack.id);
                              await PulseCastService.instance.castQueue(
                                queue.isEmpty ? [selectedTrack] : queue,
                                queue.isEmpty ? 0 : (queueIndex < 0 ? 0 : queueIndex),
                                widget.handler,
                                // Handoff from the phone at its current
                                // position instead of restarting the song.
                                startPosition: resumeAt,
                              );
                              if (sheetContext.mounted) Navigator.pop(sheetContext);
                              if (mounted) _showMessage('Casting to ${device.friendlyName}.');
                            } catch (error) {
                              if (mounted) _showMessage('Could not cast: $error');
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

  Future<void> _showTrackOptions(Track track) async {
    final isDownload = track.downloadPath != null;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: pulseSurface,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isDownload) ...[
              ListTile(
                leading: Icon(Icons.playlist_play, color: pulseRed),
                title: const Text('Play next'),
                onTap: () => Navigator.pop(context, 'next'),
              ),
              ListTile(
                leading: const Icon(
                  Icons.download_for_offline_outlined,
                  color: pulseMuted,
                ),
                title: const Text('Remove download'),
                onTap: () => Navigator.pop(context, 'remove-download'),
              ),
            ] else ...[
              ListTile(
                leading: Icon(
                  _favorites.contains(track.id)
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  color: pulseRed,
                ),
                title: Text(
                  _favorites.contains(track.id)
                      ? 'Remove from Liked Songs'
                      : 'Add to Liked Songs',
                ),
                onTap: () => Navigator.pop(context, 'favorite'),
              ),
              ListTile(
                leading: Icon(Icons.playlist_play, color: pulseRed),
                title: const Text('Play next'),
                onTap: () => Navigator.pop(context, 'next'),
              ),
              ListTile(
                leading: Icon(Icons.queue_music, color: pulseRed),
                title: const Text('Add to playlist'),
                onTap: () => Navigator.pop(context, 'playlist'),
              ),
              ListTile(
                leading: const Icon(Icons.share_outlined, color: pulseMuted),
                title: const Text('Share audio file'),
                onTap: () => Navigator.pop(context, 'share'),
              ),
              ListTile(
                leading: const Icon(
                  Icons.notifications_active_outlined,
                  color: pulseMuted,
                ),
                title: const Text('Set as ringtone'),
                onTap: () => Navigator.pop(context, 'ringtone'),
              ),
              ListTile(
                leading: const Icon(Icons.alarm_outlined, color: pulseMuted),
                title: const Text('Set as alarm sound'),
                onTap: () => Navigator.pop(context, 'alarm'),
              ),
              ListTile(
                leading: const Icon(
                  Icons.notifications_outlined,
                  color: pulseMuted,
                ),
                title: const Text('Set as notification sound'),
                onTap: () => Navigator.pop(context, 'notification'),
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline, color: pulseMuted),
                title: const Text('Delete from device'),
                onTap: () => Navigator.pop(context, 'delete'),
              ),
            ],
          ],
        ),
      ),
    );
    if (action == 'favorite') await _toggleFavorite(track.id);
    if (action == 'next') await _playNext(track);
    if (action == 'remove-download') {
      final videoId = track.videoId;
      if (videoId != null) {
        try {
          await widget.handler.downloads.remove(videoId);
          if (mounted) {
            setState(() {});
            _showMessage('Removed download of "${track.title}".');
          }
        } catch (_) {
          _showMessage('Could not remove the download.');
        }
      }
    }
    if (action == 'playlist') await _addToPlaylist(track);
    if (action == 'delete') await _confirmDeleteTrack(track);
    if (action == 'share') {
      try {
        await _mediaCatalog.shareAudio(track);
      } on PlatformException catch (error) {
        _showMessage(error.message ?? 'Could not share the audio file.');
      } on UnsupportedError catch (error) {
        _showMessage(error.message?.toString() ?? 'Sharing is not supported.');
      }
    }
    if (action == 'ringtone' || action == 'alarm' || action == 'notification') {
      final name = switch (action) {
        'ringtone' => 'ringtone',
        'alarm' => 'alarm sound',
        _ => 'notification sound',
      };
      try {
        final updated = await _mediaCatalog.setAsSystemSound(track, action!);
        _showMessage(
          updated
              ? 'Set "${track.title}" as the $name.'
              : 'Allow Pulse to modify system settings to set a $name.',
        );
      } on PlatformException catch (error) {
        _showMessage(error.message ?? 'Could not set the $name.');
      } on UnsupportedError catch (error) {
        _showMessage(
          error.message?.toString() ?? 'System sounds are not supported.',
        );
      }
    }
  }

  Future<void> _playNext(Track track) async {
    try {
      await _requestNotificationPermission();
      final currentIndex = widget.handler.currentIndex;
      final queuedTracks = widget.handler.queuedTracks;
      if (currentIndex != null &&
          currentIndex < queuedTracks.length &&
          queuedTracks[currentIndex].id == track.id) {
        _showMessage('"${track.title}" is already playing.');
        return;
      }
      await widget.handler.playNext(track);
      _showMessage('"${track.title}" will play next.');
    } on PlayerException catch (error) {
      _showMessage('Could not queue "${track.title}": ${error.message}');
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not queue the track.');
    } on StateError catch (error) {
      _showMessage(error.message);
    }
  }

  Future<void> _confirmDeleteTrack(Track track) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete from device?'),
        content: Text(
          '"${track.title}" will be deleted from your device. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final deleted = await _mediaCatalog.deleteAudio(track);
      if (!mounted) return;
      if (!deleted) {
        _showMessage('Deletion was cancelled.');
        return;
      }

      final updatedFavorites = Set<String>.from(_favorites)..remove(track.id);
      final updatedPlaylists = _playlists
          .map(
            (playlist) => PulsePlaylist(
              id: playlist.id,
              name: playlist.name,
              trackIds: playlist.trackIds
                  .where((id) => id != track.id)
                  .toList(),
            ),
          )
          .toList();
      setState(() {
        _tracks = _tracks.where((item) => item.id != track.id).toList();
        _favorites = updatedFavorites;
        _playlists = updatedPlaylists;
      });

      String? queueError;
      try {
        await widget.handler.removeFromQueue(track.id);
      } on PlayerException catch (error) {
        queueError = error.message;
      } on PlatformException catch (error) {
        queueError = error.message;
      }

      String? libraryError;
      try {
        await Future.wait([
          _store.saveFavorites(updatedFavorites),
          _store.savePlaylists(updatedPlaylists),
        ]);
      } on PlatformException catch (error) {
        libraryError = error.message;
      }
      if (!mounted) return;
      if (queueError != null) {
        _showMessage(
          '"${track.title}" was deleted, but the playback queue could not be updated: $queueError',
        );
        return;
      }
      if (libraryError != null) {
        _showMessage(
          '"${track.title}" was deleted, but library changes could not be saved: $libraryError',
        );
        return;
      }
      _showMessage('"${track.title}" deleted from your device.');
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not delete the track.');
    }
  }

  Future<void> _showPlaylist(PulsePlaylist playlist) async {
    final playlistTracks = playlist.trackIds
        .map((id) {
          for (final track in _tracks) {
            if (track.id == id) return track;
          }
          return null;
        })
        .whereType<Track>()
        .toList();
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pulseBackground,
      builder: (context) => SafeArea(
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.72,
          maxChildSize: 0.92,
          builder: (context, scrollController) => ListView(
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      playlist.name,
                      style: const TextStyle(
                        color: pulseText,
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Play playlist',
                    onPressed: playlistTracks.isEmpty
                        ? null
                        : () {
                            Navigator.pop(context, 'play');
                            _playTrack(playlistTracks.first, playlistTracks);
                          },
                    icon: Icon(Icons.play_circle, color: pulseRed),
                  ),
                  IconButton(
                    tooltip: 'Delete playlist',
                    onPressed: () => Navigator.pop(context, 'delete'),
                    icon: const Icon(Icons.delete_outline, color: pulseMuted),
                  ),
                ],
              ),
              Text(
                '${playlistTracks.length} ${playlistTracks.length == 1 ? 'track' : 'tracks'}',
                style: const TextStyle(color: pulseMuted, fontSize: 12),
              ),
              const SizedBox(height: 16),
              if (playlistTracks.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 30),
                  child: Text(
                    'Add tracks using the more options menu.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: pulseMuted),
                  ),
                )
              else
                for (var index = 0; index < playlistTracks.length; index++)
                  if (_songDisplayStyle == SongDisplayStyle.cards)
                    PulseSongCard(
                      track: playlistTracks[index],
                      isPlaying:
                          (_widgetPlaybackState?.playing ?? false) &&
                          _widgetMediaItem?.id == playlistTracks[index].id,
                      onTap: () =>
                          _playTrack(playlistTracks[index], playlistTracks),
                      onMore: () => _showTrackOptions(playlistTracks[index]),
                    )
                  else
                    PulseTrackTile(
                      track: playlistTracks[index],
                      index: index,
                      isPlaying:
                          (_widgetPlaybackState?.playing ?? false) &&
                          _widgetMediaItem?.id == playlistTracks[index].id,
                      onTap: () =>
                          _playTrack(playlistTracks[index], playlistTracks),
                      onMore: () => _showTrackOptions(playlistTracks[index]),
                    ),
            ],
          ),
        ),
      ),
    );
    if (action == 'delete') {
      final updated = _playlists
          .where((item) => item.id != playlist.id)
          .toList();
      try {
        await _store.savePlaylists(updated);
        if (mounted) {
          setState(() => _playlists = updated);
          _showMessage('Playlist deleted.');
        }
      } on PlatformException catch (error) {
        _showMessage(error.message ?? 'Could not delete the playlist.');
      }
    }
  }

  Future<void> _showQueue() async {
    final queue = List<Track>.from(widget.handler.queuedTracks);
    final initialIndex = widget.handler.currentIndex ?? 0;
    if (!mounted || queue.isEmpty) return;

    // Use a keyed row rather than estimating item heights. The queue has a
    // header and variable-height text, so index * a fixed row height can land
    // above or below the active track.
    final activeTrackKey = GlobalKey();
    var autoScrollScheduled = false;
    var userHasScrolled = false;
    Timer? autoScrollTimer;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pulseBackground,
      builder: (context) => SafeArea(
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.65,
          maxChildSize: 0.9,
          builder: (context, controller) => StreamBuilder<MediaItem?>(
            stream: widget.handler.mediaItem,
            builder: (context, mediaSnapshot) {
              final mediaItemIndex = queue.indexWhere(
                (track) => track.id == mediaSnapshot.data?.id,
              );
              return StreamBuilder<PlaybackState>(
                stream: widget.handler.playbackState,
                builder: (context, playbackSnapshot) {
                  // audio_service publishes queueIndex as the authoritative
                  // position in the active queue. MediaItem metadata can lag
                  // behind during track transitions, so prefer queueIndex and
                  // only fall back to matching the current MediaItem ID.
                  final playbackQueueIndex = playbackSnapshot.data?.queueIndex;
                  final activeIndex = playbackQueueIndex != null &&
                          playbackQueueIndex >= 0 &&
                          playbackQueueIndex < queue.length
                      ? playbackQueueIndex
                      : mediaItemIndex >= 0
                      ? mediaItemIndex
                      : initialIndex >= 0 && initialIndex < queue.length
                      ? initialIndex
                      : -1;
                  final currentId = activeIndex >= 0
                      ? queue[activeIndex].id
                      : null;

                  // Auto-position exactly once after the sheet has settled.
                  // Do not fight the listener: any manual drag cancels the
                  // pending jump and permanently takes control of scrolling.
                  if (!autoScrollScheduled && !userHasScrolled) {
                    autoScrollScheduled = true;
                    autoScrollTimer = Timer(
                      const Duration(milliseconds: 350),
                      () {
                        if (!context.mounted || userHasScrolled) return;
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (!context.mounted || userHasScrolled) return;
                          // ListView lazily builds children outside the
                          // viewport. The active row may therefore have no
                          // BuildContext yet when the sheet first opens.
                          // First move near its estimated position so Flutter
                          // builds that row, then align it precisely by key.
                          if (!controller.hasClients ||
                              !controller.position.hasContentDimensions) {
                            return;
                          }
                          // The queue sheet is laid out before this callback.
                          // Keep the active row in the cache so its context is
                          // available, then perform one precise scroll only.
                          if (!controller.hasClients ||
                              !controller.position.hasContentDimensions) {
                            return;
                          }
                          final targetContext = activeTrackKey.currentContext;
                          if (targetContext == null) return;
                          unawaited(
                            Scrollable.ensureVisible(
                              targetContext,
                              alignment: 0.25,
                              duration: const Duration(milliseconds: 500),
                              curve: Curves.easeInOutCubic,
                            ),
                          );
                        });
                      },
                    );
                  }

                  return NotificationListener<ScrollNotification>(
                    onNotification: (notification) {
                      if (notification is ScrollStartNotification &&
                          notification.dragDetails != null) {
                        userHasScrolled = true;
                        autoScrollTimer?.cancel();
                        // A user drag automatically interrupts Flutter's driven
                        // scroll activity. Avoid jumpTo here: resetting the
                        // scroll activity makes manual dragging feel sticky.
                      }
                      return false;
                    },
                    child: ListView(
                    controller: controller,
                    cacheExtent: 100000,
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    children: [
                      const Text(
                        'Up next',
                        style: TextStyle(
                          color: pulseText,
                          fontSize: 21,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (var index = 0; index < queue.length; index++)
                        Builder(
                          builder: (context) {
                            final isCurrent = queue[index].id == currentId;
                            final isActivelyPlaying =
                                isCurrent && (playbackSnapshot.data?.playing ?? false);
                            return ListTile(
                              key: isCurrent ? activeTrackKey : ValueKey(queue[index].id),
                              contentPadding: EdgeInsets.zero,
                              leading: isActivelyPlaying
                                  ? PulsePlayingIndicator(size: 20, color: pulseRed, animate: isActivelyPlaying)
                                  : Icon(Icons.music_note, color: pulseMuted),
                              title: Text(
                                queue[index].title,
                                style: TextStyle(
                                  color: isCurrent ? pulseRed : pulseText,
                                  fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                queue[index].artist,
                                style: const TextStyle(color: pulseMuted),
                              ),
                              onTap: () {
                                Navigator.pop(context);
                                widget.handler.skipToQueueItem(index);
                              },
                            );
                          },
                        ),
                    ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
    autoScrollTimer?.cancel();
  }
  void _showMessage(String message) {
    if (!mounted) return;
    _logDiagnosticEvent('ui: $message');
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _restoreDiagnosticEvents() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final previous = preferences.getStringList(_diagnosticsStorageKey) ??
          preferences.getStringList('pulse_diagnostics_events_v1') ??
          <String>[];
      // Keep anything logged during this launch while the async restore ran.
      final currentLaunch = List<String>.of(_diagnosticsEvents);
      _diagnosticsEvents
        ..clear()
        ..addAll(previous)
        ..addAll(currentLaunch);
      while (_diagnosticsEvents.length > 60) {
        _diagnosticsEvents.removeAt(0);
      }
      _logDiagnosticEvent(
        'App launch: restored ${previous.length} diagnostic event(s) from the previous launch.',
      );
    } catch (error, stackTrace) {
      _diagnosticsEvents.add(
        '${DateTime.now().toIso8601String()} Diagnostics restore failed: $error\\n$stackTrace',
      );
    }
  }

  void _logDiagnosticEvent(String message) {
    _diagnosticsEvents.add('${DateTime.now().toIso8601String()} $message');
    while (_diagnosticsEvents.length > 60) {
      _diagnosticsEvents.removeAt(0);
    }
    // Serialize writes so rapid errors cannot overwrite a newer snapshot.
    _diagnosticsWriteQueue = _diagnosticsWriteQueue.then((_) async {
      try {
        await _diagnosticsReady;
        final preferences = await SharedPreferences.getInstance();
        await preferences.setStringList(
          _diagnosticsStorageKey,
          List<String>.of(_diagnosticsEvents),
        );
      } catch (error) {
        debugPrint('Pulse could not persist diagnostics: $error');
      }
    });
  }

  Future<void> _consumeIncomingAudioIntent() async {
    try {
      final incoming = await _mediaCatalog.consumeIncomingAudioIntent();
      if (incoming == null || !mounted) return;
      await _playIncomingAudioIntent(incoming);
    } on MissingPluginException catch (error) {
      // The media channel belongs to the foreground Activity engine. It is
      // not guaranteed to exist when the app is being brought up by a
      // background audio/widget engine, so an absent intent bridge must not
      // be surfaced as a playback failure.
      _logDiagnosticEvent(
        'file manager intent bridge unavailable in this engine: $error',
      );
    } catch (error, stackTrace) {
      _logDiagnosticEvent(
        'file manager playback failed: $error\n$stackTrace',
      );
      if (mounted) _showMessage('Pulse could not play this file: $error');
    }
  }

  Future<void> _playIncomingAudioIntent(Map<String, String> incoming) async {
    if (!mounted) return;
    final uri = incoming['uri']!;
    final title = incoming['title']!;
    final mimeType = incoming['mimeType']!;
    _logDiagnosticEvent(
      'file manager: received ACTION_VIEW uri=$uri mimeType=$mimeType title=$title',
    );
    try {
      final track = Track(
        id: 'external:$uri',
        title: title,
        artist: 'Local file',
        path: uri,
      );
      await widget.handler.playTracks([track], 0);
      if (mounted) {
        _logDiagnosticEvent('file manager: playback started for $uri');
      }
    } catch (error, stackTrace) {
      _logDiagnosticEvent(
        'file manager playback failed: $error\\n$stackTrace',
      );
      if (mounted) _showMessage('Pulse could not play this file: $error');
    }
  }

  Future<void> _clearDiagnostics() async {
    // Finish restoration and all queued writes first; otherwise a delayed
    // startup write could repopulate events immediately after the user clears.
    await _diagnosticsReady;
    await _diagnosticsWriteQueue;
    _diagnosticsEvents.clear();
    DownloadStore.clearDiagnostics();
    widget.handler.clearDiagnostics();
    widget.handler.youtube.clearDiagnostics();
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.remove(_diagnosticsStorageKey);
      await preferences.remove('pulse_diagnostics_events_v1');
      // Persist an explicit empty snapshot so no stale launch can be restored.
      await preferences.setStringList(_diagnosticsStorageKey, <String>[]);
    } catch (error) {
      debugPrint('Pulse could not clear persisted diagnostics: $error');
    }
  }

  Future<String> _buildDiagnostics() async {
    await _diagnosticsReady;
    await _diagnosticsWriteQueue;
    final buffer = StringBuffer()
      ..writeln('Pulse diagnostics')
      ..writeln('captured: ${DateTime.now().toIso8601String()}');
    try {
      final info = await PackageInfo.fromPlatform();
      buffer.writeln(
        'app: ${info.version}+${info.buildNumber} (${info.packageName})',
      );
    } catch (error) {
      buffer.writeln('app: unavailable ($error)');
    }
    buffer
      ..writeln(
        'os: ${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      )
      ..writeln(
        'library: ${_tracks.length} audio, ${_videos.length} video, '
        '${_favorites.length} liked, ${_playlists.length} playlists',
      );
    try {
      buffer.writeln('androidSdk: ${await _mediaCatalog.androidSdkInt}');
    } catch (_) {}
    if (Platform.isAndroid) {
      const permissions = {
        'audio': Permission.audio,
        'video': Permission.videos,
        'notification': Permission.notification,
      };
      for (final entry in permissions.entries) {
        try {
          buffer.writeln(
            'permission.${entry.key}: ${(await entry.value.status).name}',
          );
        } catch (_) {}
      }
      try {
        buffer.writeln(
          'batteryOptimization: '
          '${await BatteryService.isIgnoringOptimizations() ? 'unrestricted' : 'restricted'}',
        );
      } catch (_) {}
    }
    final item = _widgetMediaItem;
    final state = _widgetPlaybackState;
    buffer
      ..writeln(
        'playback: ${item == null ? 'idle' : '"${item.title}" by ${item.artist ?? 'unknown'}'}',
      )
      ..writeln(
        'queue: ${widget.handler.queuedTracks.length} tracks, '
        'index ${widget.handler.currentIndex}',
      )
      ..writeln(
        'state: playing=${state?.playing}, '
        'processing=${state?.processingState}, position=$_widgetPosition',
      );
    void section(String title, List<String> lines) {
      if (lines.isEmpty) return;
      buffer
        ..writeln()
        ..writeln('[$title]');
      for (final line in lines) {
        buffer.writeln(line);
      }
    }

    section('events', _diagnosticsEvents);
    section('downloads', DownloadStore.diagnostics);
    section('player', widget.handler.diagnostics);
    section('youtube', widget.handler.youtube.diagnostics);
    return buffer.toString();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<Object?>(
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _tab != 0) {
          setState(() {
            _tab = 0;
            _showLikedOnly = false;
            _showDownloadsOnly = false;
            _selectedNavIndex = 0;
          });
        }
      },
      child: Scaffold(
        body: _loading
            ? Center(child: CircularProgressIndicator(color: pulseRed))
            : _loadingError != null
            ? _loadErrorView()
            : Column(
                children: [
                  Expanded(
                    child: StreamBuilder<MediaItem?>(
                      stream: widget.handler.mediaItem,
                      builder: (context, mediaSnapshot) {
                        final showMiniPlayer =
                            _tab != 3 && mediaSnapshot.data != null;
                        final bottomContentInset = showMiniPlayer
                            ? 104.0
                            : 28.0;
                        return StreamBuilder<PlaybackState>(
                          stream: widget.handler.playbackState,
                          builder: (context, playbackSnapshot) {
                            return Stack(
                              children: [
                                Positioned.fill(
                                  child: _mainScreens(
                                    bottomContentInset,
                                    mediaSnapshot.data?.id,
                                    playbackSnapshot.data?.playing ?? false,
                                  ),
                                ),
                                if (_mediaAccessMessage != null)
                                  Positioned(
                                    left: 14,
                                    right: 14,
                                    bottom: showMiniPlayer ? 88 : 8,
                                    child: _mediaAccessBanner(),
                                  ),
                                if (showMiniPlayer)
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    bottom: 0,
                                    child: PulseMiniPlayer(
                                      handler: widget.handler,
                                      onOpen: () => setState(() {
                                        _nowPlayingReturnTab = _tab == 3
                                            ? _nowPlayingReturnTab
                                            : _tab;
                                        _tab = 3;
                                      }),
                                      isFavorite: (id) =>
                                          _favorites.contains(id),
                                      onFavorite: _toggleFavorite,
                                    ),
                                  ),
                              ],
                            );
                          },
                        );
                      },
                    ),
                  ),
                  _bottomNavigation(),
                ],
              ),
      ),
    );
  }

  Widget _mainScreens(
    double bottomContentInset,
    String? currentTrackId,
    bool isPlaying,
  ) => IndexedStack(
    index: _tab,
    children: [
      AnimatedBuilder(
        animation: pulseThemePalette,
        builder: (context, _) => HomeScreen(
        tracks: _tracks,
        playlists: _playlists,
        onPlay: _playTrack,
        onScan: _scanMedia,
        onSearch: () => setState(() => _tab = 1),
        onOpenSettings: _openSettings,
        onOpenLibrary: () => setState(() {
          _showLikedOnly = false;
          _showPlaylistsOnly = true;
          _showDownloadsOnly = false;
          _selectedNavIndex = 1;
          _tab = 2;
        }),
        onOpenLiked: () => setState(() {
          _showLikedOnly = true;
          _showPlaylistsOnly = false;
          _showDownloadsOnly = false;
          _selectedNavIndex = 3;
          _tab = 2;
        }),
        onOpenDownloads: () => setState(() {
          _showLikedOnly = false;
          _showPlaylistsOnly = false;
          _showDownloadsOnly = true;
          _selectedNavIndex = 1;
          _tab = 2;
        }),
        onOpenVideos: () => setState(() {
          _showLikedOnly = false;
          _showPlaylistsOnly = false;
          _showDownloadsOnly = false;
          _selectedNavIndex = 4;
          _tab = 4;
        }),
        onCreatePlaylist: _createPlaylist,
        onPlaylistTap: _showPlaylist,
        onMore: _showTrackOptions,
        currentTrackId: currentTrackId,
        isPlaying: isPlaying,
        songDisplayStyle: _songDisplayStyle,
        bottomContentInset: bottomContentInset,
      ),
      ),
      SearchScreen(
        tracks: _tracks,
        onPlay: _playTrack,
        onMore: _showTrackOptions,
        onOpenSettings: _openSettings,
        currentTrackId: currentTrackId,
        isPlaying: isPlaying,
        songDisplayStyle: _songDisplayStyle,
        bottomContentInset: bottomContentInset,
      ),
      AnimatedBuilder(
        animation: widget.handler.downloads,
        builder: (context, _) => LibraryScreen(
          tracks: _tracks,
          favorites: _favorites,
          playlists: _playlists,
          showPlaylistsOnly: _showPlaylistsOnly,
          showLiked: _showLikedOnly,
          showDownloads: _showDownloadsOnly,
          downloads: widget.handler.downloads.downloadedTracks(),
          downloadStore: widget.handler.downloads,
          onRefresh: _scanMedia,
          onToggleLiked: _toggleLikedFilter,
          onPlay: _playTrack,
          onCreatePlaylist: _createPlaylist,
          onPlaylistTap: _showPlaylist,
          onMore: _showTrackOptions,
          sortOption: _sortOption,
          onSortChanged: _setSortOption,
          onSearch: () => setState(() => _tab = 1),
          onOpenSettings: _openSettings,
          currentTrackId: currentTrackId,
          isPlaying: isPlaying,
          songDisplayStyle: _songDisplayStyle,
          bottomContentInset: bottomContentInset,
        ),
      ),
      NowPlayingScreen(
        key: ValueKey(_tab == 3),
        handler: widget.handler,
        tracks: _tracks,
        favorites: _favorites,
        onFavorite: _toggleFavorite,
        onScan: _scanMedia,
        onQueue: _showQueue,
        onCollapse: () => setState(() {
          _tab = _nowPlayingReturnTab;
        }),
        onCast: _showCastDevices,
        onTogglePlayback: () => PulseCastService.instance.togglePlayback(widget.handler),
        onSeek: (position) => PulseCastService.instance.seek(position, widget.handler),
        onSkipNext: () => PulseCastService.instance.skipNext(widget.handler),
        onSkipPrevious: () => PulseCastService.instance.skipPrevious(widget.handler),
        lyricsService: _lyricsService,
      ),
      VideosScreen(
        videos: _videos,
        watchProgress: _videoWatchSnapshot,
        onPlay: _playVideo,
        onResume: _resumeVideo,
        onScan: _scanMedia,
        onOpenSettings: _openSettings,
        bottomContentInset: bottomContentInset,
      ),
      DiscoverScreen(
        handler: widget.handler,
        onPlay: _playTrack,
        onOpenSettings: _openSettings,
        currentTrackId: currentTrackId,
        isPlaying: isPlaying,
        active: _tab == 5,
        songDisplayStyle: _songDisplayStyle,
        bottomContentInset: bottomContentInset,
      ),
    ],
  );

  Widget _mediaAccessBanner() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: pulseSurface,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: pulseRed.withValues(alpha: 0.18)),
    ),
    child: Row(
      children: [
        Icon(Icons.folder_open_outlined, color: pulseRed, size: 19),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            _mediaAccessMessage!,
            style: const TextStyle(color: pulseMuted, fontSize: 11),
          ),
        ),
        TextButton(onPressed: openAppSettings, child: const Text('Settings')),
      ],
    ),
  );

  Widget _bottomNavigation() => PulseBottomNavigation(
    selectedIndex: _selectedNavIndex,
    onDestinationSelected: _selectNavigation,
  );

  void _selectNavigation(int index) {
    setState(() {
      _selectedNavIndex = index;
      switch (index) {
        case 0:
          _showLikedOnly = false;
          _showPlaylistsOnly = false;
          _showDownloadsOnly = false;
          _tab = 0;
        case 1:
          _showLikedOnly = false;
          _showPlaylistsOnly = false;
          _showDownloadsOnly = false;
          _tab = 2;
        case 2:
          _showLikedOnly = false;
          _showPlaylistsOnly = false;
          _showDownloadsOnly = false;
          _tab = 5;
        case 3:
          _showLikedOnly = true;
          _showPlaylistsOnly = false;
          _showDownloadsOnly = false;
          _tab = 2;
        case 4:
          _showLikedOnly = false;
          _showPlaylistsOnly = false;
          _showDownloadsOnly = false;
          _tab = 4;
      }
    });
  }

  Widget _loadErrorView() => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.error_outline, color: pulseRed, size: 38),
          const SizedBox(height: 12),
          const Text(
            'Could not load Pulse',
            style: TextStyle(color: pulseText, fontSize: 18),
          ),
          const SizedBox(height: 8),
          Text(
            _loadingError!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: pulseMuted),
          ),
          const SizedBox(height: 12),
          FilledButton(onPressed: _scanMedia, child: const Text('Retry scan')),
        ],
      ),
    ),
  );

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => _SettingsScreen(
          handler: widget.handler,
          store: _store,
          onScan: _scanMedia,
          onClearLibrary: _confirmClearLibrary,
          onShowMessage: _showMessage,
          songDisplayStyle: _songDisplayStyle,
          onSongDisplayChanged: _setSongDisplayStyle,
          diagnosticsBuilder: _buildDiagnostics,
          onClearDiagnostics: _clearDiagnostics,
        ),
      ),
    );
  }

  Future<void> _confirmClearLibrary() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear Pulse collections?'),
        content: const Text(
          'This clears liked songs and playlists. Your media files on the device are not changed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear library'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _store.saveFavorites({});
      await _store.savePlaylists([]);
      if (mounted) {
        setState(() {
          _favorites.clear();
          _playlists = [];
        });
        _showMessage('Pulse collections have been cleared.');
      }
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not clear your library.');
    }
  }

  void _toggleLikedFilter() {
    setState(() {
      _showLikedOnly = !_showLikedOnly;
      _showDownloadsOnly = false;
      _selectedNavIndex = _showLikedOnly ? 3 : 1;
    });
  }
}

class _CreatePlaylistDialog extends StatefulWidget {
  const _CreatePlaylistDialog();

  @override
  State<_CreatePlaylistDialog> createState() => _CreatePlaylistDialogState();
}

class _CreatePlaylistDialogState extends State<_CreatePlaylistDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('New playlist'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: 40,
      textCapitalization: TextCapitalization.words,
      decoration: const InputDecoration(hintText: 'Playlist name'),
      onSubmitted: (value) => _submit(value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => _submit(_controller.text),
        child: const Text('Create'),
      ),
    ],
  );

  void _submit(String value) {
    final name = value.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }
}

class _SettingsScreen extends StatefulWidget {
  const _SettingsScreen({
    required this.handler,
    required this.store,
    required this.onScan,
    required this.onClearLibrary,
    required this.onShowMessage,
    required this.songDisplayStyle,
    required this.onSongDisplayChanged,
    required this.diagnosticsBuilder,
    required this.onClearDiagnostics,
  });

  final PulseAudioHandler handler;
  final LibraryStore store;
  final VoidCallback onScan;
  final VoidCallback onClearLibrary;
  final ValueChanged<String> onShowMessage;
  final SongDisplayStyle songDisplayStyle;
  final ValueChanged<SongDisplayStyle> onSongDisplayChanged;
  final Future<String> Function() diagnosticsBuilder;
  final Future<void> Function() onClearDiagnostics;

  @override
  State<_SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<_SettingsScreen>
    with WidgetsBindingObserver {
  static const _updaterChannel = MethodChannel('com.pulse/updater');
  final _updater = GitHubUpdater();
  PermissionStatus? _notificationStatus;
  bool? _batteryUnrestricted;
  bool? _canInstallPackages;
  UpdateRelease? _availableUpdate;
  File? _downloadedUpdate;
  bool _checkingUpdate = false;
  bool _downloadingUpdate = false;
  double _updateProgress = 0;
  String? _updateMessage;
  late SongDisplayStyle _songDisplayStyle = widget.songDisplayStyle;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshPermission();
    _checkForUpdates();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updater.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshPermission();
      _refreshInstallPermission();
    }
  }

  Future<void> _refreshPermission() async {
    if (!Platform.isAndroid) return;
    final status = await Permission.notification.status;
    final batteryUnrestricted = await BatteryService.isIgnoringOptimizations();
    if (mounted) {
      setState(() {
        _notificationStatus = status;
        _batteryUnrestricted = batteryUnrestricted;
      });
    }
  }

  Future<void> _refreshInstallPermission() async {
    if (!Platform.isAndroid) return;
    try {
      final allowed = await _updaterChannel.invokeMethod<bool>('canInstallPackages') ?? false;
      if (mounted) setState(() => _canInstallPackages = allowed);
    } on PlatformException catch (error) {
      if (mounted) setState(() => _updateMessage = error.message ?? 'Could not check install permission.');
    }
  }

  Future<void> _checkForUpdates() async {
    if (!Platform.isAndroid || _checkingUpdate) return;
    setState(() {
      _checkingUpdate = true;
      _updateMessage = 'Checking GitHub for the latest release…';
    });
    try {
      final release = await _updater.checkForUpdate();
      final cached = release == null ? null : await _updater.cachedApkFor(release);
      if (!mounted) return;
      setState(() {
        _availableUpdate = release;
        _downloadedUpdate = cached;
        _updateMessage = release == null
            ? 'You are running the latest version.'
            : 'Pulse ${release.version} (build ${release.buildNumber}) is available.';
      });
      await _refreshInstallPermission();
    } catch (error) {
      if (mounted) setState(() => _updateMessage = 'Update check failed: $error');
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _downloadUpdate() async {
    final release = _availableUpdate;
    if (release == null || _downloadingUpdate) return;
    setState(() {
      _downloadingUpdate = true;
      _updateProgress = 0;
      _updateMessage = 'Downloading Pulse update…';
      _downloadedUpdate = null;
    });
    try {
      final file = await _updater.download(
        release,
        onProgress: (received, total) {
          if (!mounted) return;
          final progress = total > 0 ? received / total : 0.0;
          if ((progress - _updateProgress).abs() >= 0.005 || received == total) {
            setState(() => _updateProgress = progress.clamp(0.0, 1.0).toDouble());
          }
        },
      );
      if (!mounted) return;
      setState(() {
        _downloadedUpdate = file;
        _updateProgress = 1;
        _updateMessage = 'Download complete. Ready to install.';
      });
      await _refreshInstallPermission();
    } catch (error) {
      if (mounted) setState(() => _updateMessage = 'Download failed: $error');
    } finally {
      if (mounted) setState(() => _downloadingUpdate = false);
    }
  }

  Future<void> _installDownloadedUpdate() async {
    final file = _downloadedUpdate;
    if (file == null || !await file.exists()) {
      if (mounted) setState(() => _updateMessage = 'Download the update before installing.');
      return;
    }
    try {
      final allowed = await _updaterChannel.invokeMethod<bool>('canInstallPackages') ?? false;
      if (!allowed) {
        await _updaterChannel.invokeMethod<void>('requestInstallPermission');
        if (mounted) {
          setState(() {
            _canInstallPackages = false;
            _updateMessage = 'Allow Pulse to install apps in Android settings, return here, then tap Install update.';
          });
        }
        return;
      }
      await _updaterChannel.invokeMethod<void>('installApk', {'path': file.path});
      if (mounted) setState(() => _updateMessage = 'Android package installer opened. Confirm Install to finish updating Pulse.');
    } on PlatformException catch (error) {
      if (mounted) setState(() => _updateMessage = error.message ?? 'Could not start the installer.');
    }
  }

  Widget _updateCard() => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: pulseSurface,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: pulseRed.withValues(alpha: 0.22)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(color: pulseRaised, borderRadius: BorderRadius.circular(13)),
              child: Icon(Icons.system_update_alt_rounded, color: pulseRed),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Pulse app update', style: TextStyle(color: pulseText, fontWeight: FontWeight.w800, fontSize: 15)),
                  Text(
                    _availableUpdate == null
                        ? 'Check GitHub for a newer version'
                        : 'Version ${_availableUpdate!.version} · build ${_availableUpdate!.buildNumber}',
                    style: const TextStyle(color: pulseMuted, fontSize: 11),
                  ),
                ],
              ),
            ),
            if (_checkingUpdate)
              SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: pulseRed)),
          ],
        ),
        if (_updateMessage != null) ...[
          const SizedBox(height: 12),
          Text(_updateMessage!, style: const TextStyle(color: pulseMuted, fontSize: 12, height: 1.4)),
        ],
        if (_downloadingUpdate) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(value: _updateProgress, color: pulseRed, backgroundColor: pulseRaised),
          const SizedBox(height: 5),
          Text('${(_updateProgress * 100).round()}%', style: const TextStyle(color: pulseMuted, fontSize: 11)),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _checkingUpdate || _downloadingUpdate ? null : _checkForUpdates,
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: const Text('Check'),
            ),
            if (_availableUpdate != null && _downloadedUpdate == null)
              FilledButton.icon(
                onPressed: _downloadingUpdate ? null : _downloadUpdate,
                icon: const Icon(Icons.download_rounded, size: 17),
                label: const Text('Download'),
              ),
            if (_downloadedUpdate != null)
              FilledButton.icon(
                onPressed: _downloadingUpdate ? null : _installDownloadedUpdate,
                icon: const Icon(Icons.install_mobile_rounded, size: 17),
                label: Text(_canInstallPackages == false ? 'Allow & install' : 'Install update'),
              ),
          ],
        ),
      ],
    ),
  );

  Future<void> _allowBackgroundPlayback() async {
    final opened = await BatteryService.requestIgnoreOptimizations();
    widget.onShowMessage(
      opened
          ? 'Allow Pulse to ignore battery optimizations to keep playing in the background.'
          : 'Open Android battery settings and set Pulse to unrestricted.',
    );
  }

  Future<void> _openUnusedAppSettings() async {
    final opened = await BatteryService.openAppDetailsSettings();
    widget.onShowMessage(
      opened
          ? 'In App Info, open “Pause app activity if unused” and switch it off. Android requires you to change this setting yourself.'
          : 'Could not open App Info. Open Pulse from Android Settings > Apps and turn off “Pause app activity if unused”.',
    );
  }

  Future<void> _selectAccentColor(int index) async {
    pulseThemePalette.update(
      accentIndex: index,
      blackBackground: pulseThemePalette.blackBackground,
    );
    if (mounted) setState(() {});
    await _saveThemePreferences();
  }

  Future<void> _selectBackground(bool blackBackground) async {
    pulseThemePalette.update(
      accentIndex: pulseThemePalette.accentIndex,
      blackBackground: blackBackground,
    );
    if (mounted) setState(() {});
    await _saveThemePreferences();
  }

  Future<void> _saveThemePreferences() async {
    try {
      await widget.store.saveThemePreferences(
        accentIndex: pulseThemePalette.accentIndex,
        blackBackground: pulseThemePalette.blackBackground,
      );
    } on PlatformException catch (error) {
      widget.onShowMessage(error.message ?? 'Could not save theme settings.');
    }
  }

  Future<void> _enableNotifications() async {
    if (!Platform.isAndroid) return;
    final result = await Permission.notification.request();
    if (mounted) {
      setState(() => _notificationStatus = result);
      widget.onShowMessage(
        result.isGranted ? 'Playback notifications enabled.' : 'Notifications remain disabled. You can allow them in Android settings.',
      );
    }
  }

  void _openEqualizer() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pulseBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.9,
        child: EqualizerSheet(handler: widget.handler, store: widget.store),
      ),
    );
  }

  void _openThemeSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pulseBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.72,
        child: _ThemeSheet(
          onSelectAccent: _selectAccentColor,
          onSelectBackground: _selectBackground,
        ),
      ),
    );
  }

  void _selectSongLayout(SongDisplayStyle style) {
    setState(() => _songDisplayStyle = style);
    widget.onSongDisplayChanged(style);
  }

  void _openDiagnostics() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pulseBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.85,
        child: _DiagnosticsSheet(
          builder: widget.diagnosticsBuilder,
          onClearLogs: widget.onClearDiagnostics,
          onShowMessage: widget.onShowMessage,
        ),
      ),
    );
  }

  void _openSongLayoutSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pulseBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => _SongLayoutSheet(
        style: _songDisplayStyle,
        onSelect: _selectSongLayout,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: pulseThemePalette,
    builder: (context, _) => Scaffold(
    body: SafeArea(
      child: Column(
        children: [
          PulsePageHeader(
            title: 'Settings',
            leading: IconButton(
              tooltip: 'Go back',
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.arrow_back, color: pulseMuted),
            ),
            trailing: const SizedBox(width: 48, height: 48),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 20),
              children: [
                const _SettingsHeading(title: 'Updates'),
                _updateCard(),
                const SizedBox(height: 18),
                const _SettingsHeading(title: 'Personalization'),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const _SettingsIcon(icon: Icons.palette_outlined),
                  title: const Text('Themes & appearance'),
                  subtitle: const Text('Accent color and background'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: pulseRed,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Icon(Icons.chevron_right, color: pulseMuted),
                    ],
                  ),
                  onTap: _openThemeSheet,
                ),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const _SettingsIcon(
                    icon: Icons.view_agenda_outlined,
                  ),
                  title: const Text('Song layout'),
                  subtitle: Text(
                    '${_songDisplayStyle.label} · ${_songDisplayStyle == SongDisplayStyle.cards ? 'rounded cards' : 'compact rows'}',
                  ),
                  trailing: const Icon(Icons.chevron_right, color: pulseMuted),
                  onTap: _openSongLayoutSheet,
                ),
                const SizedBox(height: 18),
                const _SettingsHeading(title: 'Playback'),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const _SettingsIcon(
                    icon: Icons.notifications_active_outlined,
                  ),
                  title: const Text('Android media notifications'),
                  subtitle: Text(
                    _notificationStatus == null
                        ? 'Checking permission…'
                        : _notificationStatus!.isGranted
                        ? 'Enabled for playback; check Android settings if hidden'
                        : 'Allow notifications to control playback outside Pulse',
                  ),
                  trailing: TextButton(
                    onPressed:
                        _notificationStatus?.isPermanentlyDenied == true ||
                            _notificationStatus?.isGranted == true
                        ? openAppSettings
                        : _enableNotifications,
                    child: Text(
                      _notificationStatus?.isGranted == true
                          ? 'Settings'
                          : _notificationStatus?.isPermanentlyDenied == true
                          ? 'Settings'
                          : 'Enable',
                    ),
                  ),
                ),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const _SettingsIcon(
                    icon: Icons.battery_saver_outlined,
                  ),
                  title: const Text('Background playback'),
                  subtitle: Text(
                    _batteryUnrestricted == null
                        ? 'Checking battery settings…'
                        : _batteryUnrestricted!
                        ? 'Unrestricted — playback survives screen lock'
                        : 'Restricted — Android may stop Pulse in the background',
                  ),
                  trailing: TextButton(
                    onPressed: _batteryUnrestricted == true
                        ? null
                        : _allowBackgroundPlayback,
                    child: Text(
                      _batteryUnrestricted == true ? 'Allowed' : 'Allow',
                    ),
                  ),
                ),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const _SettingsIcon(
                    icon: Icons.pause_circle_outline_rounded,
                  ),
                  title: const Text('Pause app activity if unused'),
                  subtitle: const Text(
                    'Android may pause Pulse and revoke permissions when it is unused. Open App Info and turn this off.',
                  ),
                  trailing: TextButton(
                    onPressed: _openUnusedAppSettings,
                    child: const Text('Open'),
                  ),
                ),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const _SettingsIcon(icon: Icons.equalizer_rounded),
                  title: const Text('Equalizer'),
                  subtitle: const Text('Adjust playback frequency bands'),
                  trailing: const Icon(Icons.chevron_right, color: pulseMuted),
                  onTap: _openEqualizer,
                ),
                const SizedBox(height: 18),
                const _SettingsHeading(title: 'Your music'),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const _SettingsIcon(icon: Icons.audio_file_outlined),
                  title: const Text('Scan device media'),
                  subtitle: const Text(
                    'Find audio and video files on your device',
                  ),
                  trailing: const Icon(Icons.chevron_right, color: pulseMuted),
                  onTap: widget.onScan,
                ),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const _SettingsIcon(icon: Icons.delete_outline),
                  title: const Text('Clear Pulse collections'),
                  subtitle: const Text('Clear liked songs and playlists only'),
                  trailing: const Icon(Icons.chevron_right, color: pulseMuted),
                  onTap: widget.onClearLibrary,
                ),
                const SizedBox(height: 18),
                const _SettingsHeading(title: 'Diagnostics'),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const _SettingsIcon(icon: Icons.bug_report_outlined),
                  title: const Text('Diagnostics & logs'),
                  subtitle: const Text(
                    'Device, permission, and playback details you can copy',
                  ),
                  trailing: const Icon(Icons.chevron_right, color: pulseMuted),
                  onTap: _openDiagnostics,
                ),
                const SizedBox(height: 24),
                Center(
                  child: Text(
                    'Pulse • Offline music for Android',
                    style: TextStyle(
                      color: pulseMuted.withValues(alpha: 0.7),
                      fontSize: 11,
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
  );
}

class _ThemeSheet extends StatelessWidget {
  const _ThemeSheet({
    required this.onSelectAccent,
    required this.onSelectBackground,
  });

  final Future<void> Function(int index) onSelectAccent;
  final Future<void> Function(bool blackBackground) onSelectBackground;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: pulseThemePalette,
    builder: (context, _) => SafeArea(
      top: false,
      child: Column(
        children: [
          Center(
            child: Container(
              width: 38,
              height: 4,
              margin: const EdgeInsets.only(top: 10),
              decoration: BoxDecoration(
                color: pulseMuted.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Themes & appearance',
                        style: TextStyle(
                          color: pulseText,
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Choose your accent and background',
                        style: TextStyle(color: pulseMuted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close themes',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, color: pulseMuted),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              children: [
                const Text(
                  'Accent color',
                  style: TextStyle(
                    color: pulseText,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 14,
                  runSpacing: 14,
                  children: [
                    for (
                      var index = 0;
                      index < pulseThemeColors.length;
                      index++
                    )
                      Semantics(
                        button: true,
                        selected: pulseThemePalette.accentIndex == index,
                        label: pulseThemeColorNames[index],
                        child: InkWell(
                          onTap: () => unawaited(onSelectAccent(index)),
                          customBorder: const CircleBorder(),
                          child: Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: pulseThemeColors[index],
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: pulseThemePalette.accentIndex == index
                                    ? pulseText
                                    : Colors.transparent,
                                width: 2,
                              ),
                              boxShadow: [
                                if (pulseThemePalette.accentIndex == index)
                                  BoxShadow(
                                    color: pulseThemeColors[index].withValues(
                                      alpha: 0.45,
                                    ),
                                    blurRadius: 12,
                                  ),
                              ],
                            ),
                            child: pulseThemePalette.accentIndex == index
                                ? const Icon(
                                    Icons.check_rounded,
                                    size: 19,
                                    color: Colors.black,
                                  )
                                : null,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 28),
                const Text(
                  'Background',
                  style: TextStyle(
                    color: pulseText,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(
                      value: false,
                      label: Text('Grey'),
                      icon: Icon(Icons.blur_on_outlined),
                    ),
                    ButtonSegment(
                      value: true,
                      label: Text('Black'),
                      icon: Icon(Icons.dark_mode_outlined),
                    ),
                  ],
                  selected: {pulseThemePalette.blackBackground},
                  onSelectionChanged: (selection) =>
                      unawaited(onSelectBackground(selection.first)),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _SongLayoutSheet extends StatefulWidget {
  const _SongLayoutSheet({required this.style, required this.onSelect});

  final SongDisplayStyle style;
  final ValueChanged<SongDisplayStyle> onSelect;

  @override
  State<_SongLayoutSheet> createState() => _SongLayoutSheetState();
}

class _SongLayoutSheetState extends State<_SongLayoutSheet> {
  late SongDisplayStyle _style = widget.style;

  void _select(SongDisplayStyle style) {
    setState(() => _style = style);
    widget.onSelect(style);
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 38,
              height: 4,
              margin: const EdgeInsets.only(bottom: 18),
              decoration: BoxDecoration(
                color: pulseMuted.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
          const Text(
            'Song layout',
            style: TextStyle(
              color: pulseText,
              fontSize: 20,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Choose how songs appear across Pulse',
            style: TextStyle(color: pulseMuted, fontSize: 12),
          ),
          const SizedBox(height: 18),
          SegmentedButton<SongDisplayStyle>(
            segments: const [
              ButtonSegment(
                value: SongDisplayStyle.cards,
                label: Text('Cards'),
                icon: Icon(Icons.view_agenda_outlined),
              ),
              ButtonSegment(
                value: SongDisplayStyle.plain,
                label: Text('List'),
                icon: Icon(Icons.view_list_rounded),
              ),
            ],
            selected: {_style},
            onSelectionChanged: (selection) => _select(selection.first),
          ),
          const SizedBox(height: 16),
          const Text(
            'Cards show artwork in a rounded tile. '
            'List uses compact rows throughout the app.',
            style: TextStyle(color: pulseMuted, fontSize: 12, height: 1.5),
          ),
        ],
      ),
    ),
  );
}

class _DiagnosticsSheet extends StatefulWidget {
  const _DiagnosticsSheet({
    required this.builder,
    required this.onClearLogs,
    required this.onShowMessage,
  });

  final Future<String> Function() builder;
  final Future<void> Function() onClearLogs;
  final ValueChanged<String> onShowMessage;

  @override
  State<_DiagnosticsSheet> createState() => _DiagnosticsSheetState();
}

class _DiagnosticsSheetState extends State<_DiagnosticsSheet> {
  String? _report;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final report = await widget.builder();
      if (mounted) setState(() => _report = report);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _copy() async {
    final report = _report;
    if (report == null) return;
    await Clipboard.setData(ClipboardData(text: report));
    widget.onShowMessage('Diagnostics copied to clipboard.');
  }

  Future<void> _clearLogs() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Clear all diagnostics?'),
        content: const Text(
          'This clears the events, download, player, and YouTube logs currently stored in memory. It does not delete music or downloads.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Clear all logs'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.onClearLogs();
      await _load();
      widget.onShowMessage('All diagnostics logs cleared.');
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Column(
      children: [
        Center(
          child: Container(
            width: 38,
            height: 4,
            margin: const EdgeInsets.only(top: 10),
            decoration: BoxDecoration(
              color: pulseMuted.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Diagnostics',
                      style: TextStyle(
                        color: pulseText,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Copy this and send it when reporting a problem',
                      style: TextStyle(color: pulseMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Close diagnostics',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded, color: pulseMuted),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _report == null ? null : _copy,
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: const Text('Copy all'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _report == null ? null : _clearLogs,
                icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                label: const Text('Clear logs'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: _report == null
              ? Center(
                  child: _error == null
                      ? CircularProgressIndicator(color: pulseRed)
                      : Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            'Could not build diagnostics: $_error',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: pulseMuted),
                          ),
                        ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                  child: SelectableText(
                    _report!,
                    style: const TextStyle(
                      color: pulseText,
                      fontSize: 11,
                      height: 1.5,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
        ),
      ],
    ),
  );
}

class _SettingsHeading extends StatelessWidget {
  const _SettingsHeading({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: pulseThemePalette,
    builder: (context, _) => Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 6),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          color: pulseRed,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.2,
        ),
      ),
    ),
  );
}

class _SettingsIcon extends StatelessWidget {
  const _SettingsIcon({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: pulseThemePalette,
    builder: (context, _) => Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        color: pulseRaised,
        borderRadius: BorderRadius.circular(13),
      ),
      child: Icon(icon, color: pulseRed),
    ),
  );
}
