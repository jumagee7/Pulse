import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:just_audio/just_audio.dart';

import '../models/track.dart';
import 'download_store.dart';
import 'library_store.dart';
import 'media_catalog.dart';
import 'cast_service.dart';
import 'youtube_service.dart';

class PulseAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  factory PulseAudioHandler() {
    final isAndroid = Platform.isAndroid;
    final player = AudioPlayer();
    return PulseAudioHandler._(player, isAndroid);
  }

  PulseAudioHandler._(this._player, this.equalizerSupported) {
    _youtube = YoutubeService();
    downloads = DownloadStore(youtube: _youtube);
    _sessionStore = LibraryStore();
    unawaited(downloads.load());
    _player.playbackEventStream.listen(
      _broadcastState,
      onError: (Object error, StackTrace stackTrace) {
        _logDiagnostic('playback error: $error');
        playbackState.add(
          playbackState.value.copyWith(
            processingState: AudioProcessingState.error,
          ),
        );
      },
    );
    _player.currentIndexStream.listen((index) {
      if (index != null && index < _tracks.length) {
        unawaited(publishTrackMetadata(_tracks[index]));
        _maybeExtendQueue(index);
        _lastPersistedPositionBucket = -1;
        unawaited(_persistPlaybackSession());
      }
    });
    _player.durationStream.listen((duration) {
      final index = _player.currentIndex;
      if (duration != null && index != null && index < _tracks.length) {
        unawaited(publishTrackMetadata(_tracks[index], duration: duration));
      }
    });
    // just_audio's position stream provides periodic position updates while
    // playing. Use its player-managed lifecycle rather than a detached Timer,
    // which can outlive a widget test or handler owner.
    _player.positionStream.listen((position) {
      if (_player.playing && !PulseCastService.instance.isConnected) {
        _broadcastState(_player.playbackEvent);
      }
      final bucket = position.inSeconds ~/ 5;
      if (bucket != _lastPersistedPositionBucket) {
        _lastPersistedPositionBucket = bucket;
        unawaited(_persistPlaybackSession());
      }
    });
  }

  final AudioPlayer _player;
  final bool equalizerSupported;
  late final YoutubeService _youtube;

  /// Downloaded YouTube tracks, keyed by video id. Playback prefers the local
  /// file whenever a track has been downloaded.
  late final DownloadStore downloads;
  late final LibraryStore _sessionStore;
  Future<void> _sessionWriteQueue = Future<void>.value();
  Future<bool>? _sessionRestoreFuture;
  bool _sessionRestoreAttempted = false;
  bool _sourcesLoaded = false;
  int _pendingInitialIndex = 0;
  Duration _pendingInitialPosition = Duration.zero;
  bool _pendingShuffleEnabled = false;
  LoopMode _pendingLoopMode = LoopMode.off;
  int _lastPersistedPositionBucket = -1;
  List<Track> _tracks = const [];
  List<Track>? _libraryTracks;

  /// How many upcoming tracks should remain queued before the handler asks for
  /// more. Keeps an endless queue topped up well ahead of the current track.
  static const _endlessLookahead = 3;

  /// Optional supplier of the next batch of tracks for an endless queue.
  Future<void> Function()? _queueExtender;
  bool _extendInFlight = false;

  final List<String> _diagnostics = [];

  /// Recent playback/handler errors, newest last. Surfaced in Settings so
  /// failures can be reported without logcat access.
  List<String> get diagnostics => List.unmodifiable(_diagnostics);

  void clearDiagnostics() => _diagnostics.clear();

  void _logDiagnostic(String message) {
    _diagnostics.add('${DateTime.now().toIso8601String()} $message');
    if (_diagnostics.length > 40) _diagnostics.removeAt(0);
  }

  int _metadataPublishGeneration = 0;

  /// Publishes metadata using the same exact-track artwork policy as the
  /// library list. A generation token prevents a slow artwork lookup for a
  /// previous track from overwriting the currently selected track's metadata.
  Future<void> publishTrackMetadata(Track track, {Duration? duration}) async {
    final generation = ++_metadataPublishGeneration;
    final resolvedDuration = duration ??
        _player.duration ??
        (track.durationMs > 0
            ? Duration(milliseconds: track.durationMs)
            : null);
    final fallback = track.toMediaItem().copyWith(duration: resolvedDuration);
    try {
      Uint8List? artwork;

      // Downloaded tracks have a per-track artwork sidecar. The library rows
      // display this exact file directly, so use it as the source of truth for
      // Now Playing and the Android notification too. Do not let an embedded
      // MP4 cover (or a shared MediaStore album cover) override that sidecar.
      final artworkUri = track.artworkUri;
      if (artworkUri?.startsWith('file://') == true) {
        try {
          final sidecar = File(Uri.parse(artworkUri!).toFilePath());
          if (await sidecar.exists()) {
            artwork = await sidecar.readAsBytes();
          }
        } catch (error) {
          _logDiagnostic(
            'downloaded artwork sidecar read failed for ${track.id}: $error',
          );
        }
      }

      if (generation != _metadataPublishGeneration) return;
      if (artwork == null || artwork.isEmpty) {
        artwork = await MediaCatalog().loadArtwork(
          track.artworkUri,
          mediaUri: track.path,
          preferExactArtwork: true,
        );
      }
      if (generation != _metadataPublishGeneration) return;
      if (artwork != null && artwork.isNotEmpty) {
        final directory = Directory(
          '${Directory.systemTemp.path}/pulse_notification_artwork',
        );
        await directory.create(recursive: true);
        if (generation != _metadataPublishGeneration) return;
        final isPng = artwork.length > 8 &&
            artwork[0] == 0x89 &&
            artwork[1] == 0x50 &&
            artwork[2] == 0x4E &&
            artwork[3] == 0x47;
        final safeId = track.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
        final file = File(
          '${directory.path}/$safeId.${isPng ? 'png' : 'jpg'}',
        );
        await file.writeAsBytes(artwork, flush: true);
        if (generation != _metadataPublishGeneration) return;
        mediaItem.add(fallback.copyWith(artUri: Uri.file(file.path)));
        return;
      }
    } catch (error) {
      if (generation != _metadataPublishGeneration) return;
      _logDiagnostic(
        'notification artwork resolution failed for ${track.id}: $error',
      );
    }
    if (generation == _metadataPublishGeneration) {
      mediaItem.add(fallback);
    }
  }
  AudioPlayer get player => _player;
  List<Track> get queuedTracks => _tracks;
  int? get currentIndex => _player.currentIndex;
  YoutubeService get youtube => _youtube;

  Future<void> playTracks(List<Track> tracks, int initialIndex) async {
    if (tracks.isEmpty || initialIndex < 0 || initialIndex >= tracks.length) {
      throw ArgumentError('A valid track queue is required.');
    }

    _tracks = List.unmodifiable(tracks);
    _sessionRestoreAttempted = true;
    queue.add(_tracks.map((track) => track.toMediaItem()).toList());
    if (PulseCastService.instance.isConnected) {
      await PulseCastService.instance.castQueue(
        _tracks, initialIndex, this,
        startPosition: Duration.zero,
      );
      return;
    }
    await _player.setAudioSources(
      _tracks.map(_audioSourceFor).toList(),
      initialIndex: initialIndex,
    );
    _sourcesLoaded = true;
    _pendingInitialIndex = initialIndex;
    _pendingInitialPosition = Duration.zero;
    await publishTrackMetadata(_tracks[initialIndex]);
    await _persistPlaybackSession();
    await _player.play();
  }

  Future<void> restoreTracks(
    List<Track> tracks,
    int initialIndex, {
    Duration initialPosition = Duration.zero,
    bool shuffleEnabled = false,
    LoopMode loopMode = LoopMode.off,
  }) async {
    if (tracks.isEmpty || initialIndex < 0 || initialIndex >= tracks.length) {
      throw ArgumentError('A valid track queue is required.');
    }

    _tracks = List.unmodifiable(tracks);
    _sessionRestoreAttempted = true;
    queue.add(_tracks.map((track) => track.toMediaItem()).toList());
    // Hydrate the saved queue without preparing the network source. Preparing
    // a YouTube source here can block app startup for the extractor timeout.
    // The actual source is prepared only after an explicit Play action.
    _sourcesLoaded = false;
    _pendingInitialIndex = initialIndex;
    _pendingInitialPosition = initialPosition;
    _pendingShuffleEnabled = shuffleEnabled;
    _pendingLoopMode = loopMode;
    // Metadata/artwork is ancillary: never hold app startup or widget service
    // restoration open while resolving an image from MediaStore/network.
    mediaItem.add(_tracks[initialIndex].toMediaItem());
    unawaited(publishTrackMetadata(_tracks[initialIndex]));
  }

  Future<void> playNext(Track track) async {
    final currentIndex = _player.currentIndex;
    if (_tracks.isEmpty ||
        currentIndex == null ||
        currentIndex >= _tracks.length) {
      await playTracks([track], 0);
      return;
    }
    if (_tracks[currentIndex].id == track.id) return;

    final existingIndex = _tracks.indexWhere(
      (queuedTrack) => queuedTrack.id == track.id,
    );
    final updatedTracks = List<Track>.from(_tracks);
    if (existingIndex >= 0) updatedTracks.removeAt(existingIndex);
    final updatedCurrentIndex =
        currentIndex -
        (existingIndex >= 0 && existingIndex < currentIndex ? 1 : 0);
    final insertionIndex = updatedCurrentIndex + 1;
    updatedTracks.insert(insertionIndex, track);

    final wasPlaying = _player.playing;
    final position = _player.position;
    if (_player.shuffleModeEnabled) {
      final order = playNextShuffleIndices(
        effectiveIndices: _player.effectiveIndices,
        currentIndex: updatedCurrentIndex,
        insertionIndex: insertionIndex,
        removedIndex: existingIndex < 0 ? null : existingIndex,
      );
      await _player.setAudioSources(
        updatedTracks.map(_audioSourceFor).toList(),
        initialIndex: updatedCurrentIndex,
        initialPosition: position,
        shuffleOrder: _PlayNextShuffleOrder(order),
      );
      if (wasPlaying) await _player.play();
    } else if (existingIndex >= 0) {
      await _player.setAudioSources(
        updatedTracks.map(_audioSourceFor).toList(),
        initialIndex: updatedCurrentIndex,
        initialPosition: position,
      );
      if (wasPlaying) await _player.play();
    } else {
      await _player.insertAudioSource(insertionIndex, _audioSourceFor(track));
    }
    _tracks = List.unmodifiable(updatedTracks);
    queue.add(_tracks.map((item) => item.toMediaItem()).toList());
    await publishTrackMetadata(_tracks[updatedCurrentIndex]);
    await _persistPlaybackSession();
  }

  /// Appends new tracks to the end of the current queue without interrupting
  /// playback. Used by Discover to keep the endless queue growing.
  Future<void> appendToQueue(List<Track> tracks) async {
    if (tracks.isEmpty) return;
    if (_tracks.isEmpty) {
      await playTracks(tracks, 0);
      return;
    }
    final existing = _tracks.map((track) => track.id).toSet();
    final additions = tracks
        .where((track) => !existing.contains(track.id))
        .toList();
    if (additions.isEmpty) return;
    _tracks = List.unmodifiable([..._tracks, ...additions]);
    queue.add(_tracks.map((track) => track.toMediaItem()).toList());
    await _player.addAudioSources(additions.map(_audioSourceFor).toList());
    await _persistPlaybackSession();
  }

  /// Registers (or clears) a supplier that keeps an endless queue growing.
  ///
  /// The handler calls [extender] whenever playback nears the end of the
  /// current queue, so the queue never runs dry and grows a small batch at a
  /// time rather than all at once.
  void setQueueExtender(Future<void> Function()? extender) {
    _queueExtender = extender;
  }

  void _maybeExtendQueue(int index) {
    final extender = _queueExtender;
    if (extender == null || _extendInFlight) return;
    if (_tracks.length - index > _endlessLookahead) return;
    _extendInFlight = true;
    unawaited(() async {
      try {
        await extender();
      } catch (_) {
        // The feed surfaces its own error state; keep playback uninterrupted.
      } finally {
        _extendInFlight = false;
      }
    }());
  }

  Future<void> removeFromQueue(String trackId) async {
    if (!_tracks.any((track) => track.id == trackId)) return;
    final wasPlaying = _player.playing;
    final currentTrack = currentIndex != null && currentIndex! < _tracks.length
        ? _tracks[currentIndex!]
        : null;
    final position = _player.position;
    final remaining = _tracks.where((track) => track.id != trackId).toList();
    if (remaining.isEmpty) {
      _tracks = const [];
      queue.add(const []);
      mediaItem.add(null);
      await _player.stop();
      return;
    }

    final currentWasRemoved = currentTrack?.id == trackId;
    final nextIndex = currentWasRemoved
        ? (currentIndex! < remaining.length ? currentIndex! : 0)
        : remaining.indexWhere((track) => track.id == currentTrack?.id);
    final index = nextIndex < 0 ? 0 : nextIndex;
    _tracks = List.unmodifiable(remaining);
    queue.add(_tracks.map((track) => track.toMediaItem()).toList());
    await _player.setAudioSources(
      _tracks.map(_audioSourceFor).toList(),
      initialIndex: index,
      initialPosition: currentWasRemoved ? Duration.zero : position,
    );
    await publishTrackMetadata(_tracks[index]);
    if (wasPlaying) await _player.play();
    await _persistPlaybackSession();
  }

  Future<void> toggle() async {
    if (_tracks.isEmpty && !PulseCastService.instance.isConnected) {
      final restored = await _restoreSavedSession();
      if (restored) {
        await _ensureAudioSourcesLoaded();
        await _player.play();
        return;
      }
    }
    if (PulseCastService.instance.isConnected) {
      await PulseCastService.instance.togglePlayback(this);
      return;
    }
    if (_player.playing) {
      await pause();
    } else {
      await play();
    }
  }

  /// Mirrors the receiver's state into Android media controls. The phone's
  /// local decoder remains paused during Cast, so local player events cannot
  /// be used to decide whether the remote session is playing.
  void publishCastPlaybackState({
    required bool playing,
    required Duration position,
    int? queueIndex,
  }) {
    final previous = playbackState.value;
    playbackState.add(previous.copyWith(
      controls: [
        MediaControl.skipToPrevious,
        playing ? MediaControl.pause : MediaControl.play,
        MediaControl.skipToNext,
      ],
      androidCompactActionIndices: const [0, 1, 2],
      processingState: AudioProcessingState.ready,
      playing: playing,
      updatePosition: position,
      bufferedPosition: position,
      queueIndex: queueIndex ?? previous.queueIndex,
    ));
  }

  @override
  Future<void> play() async {
    if (_tracks.isEmpty && !PulseCastService.instance.isConnected) {
      final restored = await _restoreSavedSession();
      if (!restored) return;
    }
    if (PulseCastService.instance.isConnected) {
      await PulseCastService.instance.playOnCast(this);
      return;
    }
    await _ensureAudioSourcesLoaded();
    await _player.play();
    unawaited(_persistPlaybackSession());
  }

  @override
  Future<void> pause() async {
    if (PulseCastService.instance.isConnected) {
      await PulseCastService.instance.pauseOnCast();
      return;
    }
    await _player.pause();
    await _persistPlaybackSession();
  }

  @override
  Future<void> stop() async {
    await _persistPlaybackSession();
    await _player.stop();
    await super.stop();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_tracks.isEmpty && !PulseCastService.instance.isConnected) {
      await _restoreSavedSession();
    }
    if (PulseCastService.instance.isConnected) {
      await PulseCastService.instance.seekOnCast(position);
      return;
    }
    if (_tracks.isNotEmpty) await _ensureAudioSourcesLoaded();
    await _player.seek(position);
    await _persistPlaybackSession();
  }

  @override
  Future<void> skipToNext() async {
    if (_tracks.isEmpty && !PulseCastService.instance.isConnected) {
      await _restoreSavedSession();
    }
    if (PulseCastService.instance.isConnected) {
      await PulseCastService.instance.skipNext(this);
    } else if (_tracks.isNotEmpty) {
      await _ensureAudioSourcesLoaded();
      if (_player.hasNext) await _player.seekToNext();
      await _player.play();
    }
    await _persistPlaybackSession();
  }

  @override
  Future<void> skipToPrevious() async {
    if (_tracks.isEmpty && !PulseCastService.instance.isConnected) {
      await _restoreSavedSession();
    }
    if (PulseCastService.instance.isConnected) {
      await PulseCastService.instance.skipPrevious(this);
      return;
    }
    if (_tracks.isNotEmpty && !_sourcesLoaded) {
      await _ensureAudioSourcesLoaded();
    }
    if (_player.position > const Duration(seconds: 3)) {
      await _player.seek(Duration.zero);
    } else if (_player.hasPrevious) {
      await _player.seekToPrevious();
    }
    if (_tracks.isNotEmpty) await _persistPlaybackSession();
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    if (index < 0 || index >= _tracks.length) return;
    if (PulseCastService.instance.isConnected) {
      await PulseCastService.instance.castQueue(
        _tracks, index, this,
        startPosition: Duration.zero,
      );
      return;
    }
    await _ensureAudioSourcesLoaded();
    await _player.seek(Duration.zero, index: index);
    await _persistPlaybackSession();
    await _player.play();
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    if (!_sourcesLoaded) {
      _pendingShuffleEnabled = shuffleMode == AudioServiceShuffleMode.all;
      await _persistPlaybackSession();
      return;
    }
    if (shuffleMode == AudioServiceShuffleMode.all &&
        !_player.shuffleModeEnabled) {
      await _player.shuffle();
    }
    await _player.setShuffleModeEnabled(
      shuffleMode == AudioServiceShuffleMode.all,
    );
    _broadcastState(_player.playbackEvent);
    await _persistPlaybackSession();
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    final mode = switch (repeatMode) {
      AudioServiceRepeatMode.one => LoopMode.one,
      AudioServiceRepeatMode.all ||
      AudioServiceRepeatMode.group => LoopMode.all,
      _ => LoopMode.off,
    };
    if (!_sourcesLoaded) {
      _pendingLoopMode = mode;
      await _persistPlaybackSession();
      return;
    }
    await _player.setLoopMode(mode);
    _broadcastState(_player.playbackEvent);
    await _persistPlaybackSession();
  }

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async {
    if (parentMediaId != AudioService.browsableRootId &&
        parentMediaId != AudioService.recentRootId) {
      return const [];
    }
    return (await _browseTracks()).map((track) => track.toMediaItem()).toList();
  }

  @override
  Future<MediaItem?> getMediaItem(String mediaId) async {
    for (final track in _tracks) {
      if (track.id == mediaId) return track.toMediaItem();
    }
    for (final track in await _browseTracks()) {
      if (track.id == mediaId) return track.toMediaItem();
    }
    return null;
  }

  @override
  Future<List<MediaItem>> search(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return const [];
    return (await _browseTracks())
        .where(
          (track) =>
              track.title.toLowerCase().contains(needle) ||
              track.artist.toLowerCase().contains(needle),
        )
        .map((track) => track.toMediaItem())
        .toList();
  }

  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async {
    final tracks = await _browseTracks();
    final index = tracks.indexWhere((track) => track.id == mediaId);
    if (index >= 0) await playTracks(tracks, index);
  }

  @override
  Future<void> playMediaItem(MediaItem mediaItem) =>
      playFromMediaId(mediaItem.id);

  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    final results = await search(query, extras);
    if (results.isNotEmpty) await playMediaItem(results.first);
  }

  Future<List<Track>> _browseTracks() async {
    final library = await _browseLibrary();
    return library.isNotEmpty ? library : _tracks;
  }

  Future<List<Track>> _browseLibrary() async {
    final cached = _libraryTracks;
    if (cached != null) return cached;
    try {
      final tracks = await MediaCatalog().scanAudio();
      if (tracks.isNotEmpty) _libraryTracks = tracks;
      return tracks;
    } catch (_) {
      return const [];
    }
  }

  Future<bool> _restoreSavedSession({bool autoplay = false}) async {
    if (_tracks.isNotEmpty) {
      if (autoplay && !_player.playing) {
        await _ensureAudioSourcesLoaded();
        await _player.play();
      }
      return true;
    }
    final pending = _sessionRestoreFuture;
    if (pending != null) {
      final restored = await pending;
      if (restored && autoplay && !_player.playing) {
        await _ensureAudioSourcesLoaded();
        await _player.play();
      }
      return restored;
    }
    if (_sessionRestoreAttempted) return false;
    _sessionRestoreAttempted = true;
    final restore = () async {
      try {
        final snapshot = await _sessionStore.loadPlaybackSnapshot();
        if (snapshot == null || snapshot.tracks.isEmpty) return false;
        final currentIndex = snapshot.currentIndex;
        final durationMs = snapshot.tracks[currentIndex].durationMs;
        final position = durationMs > 0 &&
                snapshot.position.inMilliseconds >= durationMs
            ? Duration(milliseconds: durationMs - 1)
            : snapshot.position;
        final restoredTracks = snapshot.tracks.map((track) {
          final downloadPath = track.downloadPath;
          if (downloadPath == null || File(downloadPath).existsSync()) {
            return track;
          }
          return Track(
            id: track.id,
            title: track.title,
            artist: track.artist,
            path: track.path,
            durationMs: track.durationMs,
            artworkUri: track.artworkUri,
            videoId: track.videoId,
          );
        }).toList(growable: false);
        await restoreTracks(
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
        if (autoplay) {
          await _ensureAudioSourcesLoaded();
          await _player.play();
        }
        _logDiagnostic(
          'restored saved playback session: ${restoredTracks[currentIndex].id} at ${position.inSeconds}s',
        );
        return true;
      } catch (error) {
        _logDiagnostic('saved playback session restore failed: $error');
        return false;
      }
    }();
    _sessionRestoreFuture = restore;
    try {
      return await restore;
    } finally {
      _sessionRestoreFuture = null;
    }
  }

  Future<void> _ensureAudioSourcesLoaded() async {
    if (_sourcesLoaded) return;
    if (_tracks.isEmpty) return;
    await _player.setAudioSources(
      _tracks.map(_audioSourceFor).toList(),
      initialIndex: _pendingInitialIndex.clamp(0, _tracks.length - 1).toInt(),
      initialPosition: _pendingInitialPosition,
      useLazyPreparation: true,
    );
    if (_pendingShuffleEnabled) {
      await _player.shuffle();
      await _player.setShuffleModeEnabled(true);
    }
    await _player.setLoopMode(_pendingLoopMode);
    _sourcesLoaded = true;
    _broadcastState(_player.playbackEvent);
  }

  Future<void> persistPlaybackSession() => _persistPlaybackSession();

  Future<void> _persistPlaybackSession() async {
    if (PulseCastService.instance.isConnected) return;
    final currentIndex = _player.currentIndex;
    if (_tracks.isEmpty ||
        currentIndex == null ||
        currentIndex < 0 ||
        currentIndex >= _tracks.length) {
      return;
    }
    final tracks = List<Track>.from(_tracks);
    final duration = _player.duration;
    final currentTrack = tracks[currentIndex];
    if (duration != null && duration.inMilliseconds > currentTrack.durationMs) {
      tracks[currentIndex] = Track(
        id: currentTrack.id,
        title: currentTrack.title,
        artist: currentTrack.artist,
        path: currentTrack.path,
        durationMs: duration.inMilliseconds,
        artworkUri: currentTrack.artworkUri,
        videoId: currentTrack.videoId,
        downloadPath: currentTrack.downloadPath,
      );
    }
    const queueLimit = 100;
    final first = tracks.length > queueLimit
        ? (currentIndex - queueLimit ~/ 2)
            .clamp(0, tracks.length - queueLimit)
            .toInt()
        : 0;
    final last = (first + queueLimit).clamp(0, tracks.length).toInt();
    final repeat = switch (_player.loopMode) {
      LoopMode.one => 'one',
      LoopMode.all => 'all',
      LoopMode.off => 'off',
    };
    final write = _sessionWriteQueue.catchError((_) {}).then((_) async {
      await _sessionStore.savePlaybackSnapshot(
        tracks: tracks.sublist(first, last),
        currentIndex: currentIndex - first,
        position: _player.position,
        shuffleEnabled: _player.shuffleModeEnabled,
        repeatMode: repeat,
      );
    });
    _sessionWriteQueue = write;
    try {
      await write;
    } catch (error) {
      _logDiagnostic('playback checkpoint save failed: $error');
    }
  }

  void _broadcastState(PlaybackEvent event) {
    final processingState = switch (_player.processingState) {
      ProcessingState.idle => AudioProcessingState.idle,
      ProcessingState.loading => AudioProcessingState.loading,
      ProcessingState.buffering => AudioProcessingState.buffering,
      ProcessingState.ready => AudioProcessingState.ready,
      ProcessingState.completed => AudioProcessingState.completed,
    };
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          _player.playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processingState,
        playing: _player.playing,
        updatePosition: _player.position,
        bufferedPosition: _player.bufferedPosition,
        speed: _player.speed,
        queueIndex: event.currentIndex,
        repeatMode: switch (_player.loopMode) {
          LoopMode.one => AudioServiceRepeatMode.one,
          LoopMode.all => AudioServiceRepeatMode.all,
          _ => AudioServiceRepeatMode.none,
        },
        shuffleMode: _player.shuffleModeEnabled
            ? AudioServiceShuffleMode.all
            : AudioServiceShuffleMode.none,
      ),
    );
  }

  AudioSource _audioSourceFor(Track track) {
    if (track.isYoutube) {
      final localPath =
          track.downloadPath ?? downloads.localPathFor(track.videoId!);
      if (localPath != null) {
        return AudioSource.uri(Uri.file(localPath), tag: track.toMediaItem());
      }
      return YoutubeStreamAudioSource(
        videoId: track.videoId!,
        service: _youtube,
        tag: track.toMediaItem(),
      );
    }
    return AudioSource.uri(Uri.parse(track.path), tag: track.toMediaItem());
  }
}

class _PlayNextShuffleOrder extends DefaultShuffleOrder {
  _PlayNextShuffleOrder(this._initialOrder);

  final List<int> _initialOrder;
  bool _useInitialOrder = true;

  @override
  void clear() {
    super.clear();
    _useInitialOrder = true;
  }

  @override
  void insert(int index, int count) {
    if (_useInitialOrder && index == 0 && count == _initialOrder.length) {
      indices.addAll(_initialOrder);
      _useInitialOrder = false;
      return;
    }
    _useInitialOrder = false;
    super.insert(index, count);
  }
}

@visibleForTesting
List<int> playNextShuffleIndices({
  required List<int> effectiveIndices,
  required int currentIndex,
  required int insertionIndex,
  int? removedIndex,
}) {
  final order = <int>[];
  for (final oldIndex in effectiveIndices) {
    if (oldIndex == removedIndex) continue;
    final afterRemoval = removedIndex != null && oldIndex > removedIndex
        ? oldIndex - 1
        : oldIndex;
    order.add(afterRemoval >= insertionIndex ? afterRemoval + 1 : afterRemoval);
  }
  final currentOrderIndex = order.indexOf(currentIndex);
  if (currentOrderIndex < 0) {
    throw StateError('The current track is missing from the playback order.');
  }
  order.insert(currentOrderIndex + 1, insertionIndex);
  return order;
}
