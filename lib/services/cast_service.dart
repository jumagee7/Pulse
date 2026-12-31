import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_chrome_cast/flutter_chrome_cast.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../models/track.dart';
import 'music_handler.dart';
import 'media_catalog.dart';

/// Google Cast sender plus a small LAN media bridge. The receiver fetches
/// media from the phone, so local files and YouTube streams use the same URL
/// shape and YouTube's extractor User-Agent/range handling stays on-device.
class PulseCastService {
  PulseCastService._();
  static final PulseCastService instance = PulseCastService._();

  HttpServer? _server;
  HttpClient? _http;
  String? _host;
  final Map<String, Track> _tracksById = {};
  final Map<String, VideoTrack> _videosById = {};
  String? _activeVideoId;
  final Map<String, String> _preparedFiles = {};
  PulseAudioHandler? _handler;
  StreamSubscription<dynamic>? _mediaStatusSubscription;
  StreamSubscription<dynamic>? _sessionSubscription;
  StreamSubscription<dynamic>? _queueSubscription;
  StreamSubscription<dynamic>? _loopModeSubscription;
  StreamSubscription<dynamic>? _shuffleModeSubscription;
  StreamSubscription<dynamic>? _shuffleIndicesSubscription;
  Timer? _remotePositionTimer;
  Timer? _queueModeSyncTimer;
  Duration _lastRemotePosition = Duration.zero;
  String? _lastRemoteContentId;
  bool _disconnecting = false;
  bool _recoveringSession = false;
  // Prevent a slower earlier selection from overwriting a newer Cast queue.
  int _queueLoadGeneration = 0;
  final String _token = List.generate(16,
    (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  Duration? _seekTarget;
  DateTime _seekDeadline = DateTime(0);
  Duration _lastPosition = Duration.zero;
  int? _lastIndex;
  int _lostTicks = 0;

  bool get isCastingAudio => isConnected && _activeVideoId == null && _tracksById.isNotEmpty;
  Duration get position {
    final actual = GoogleCastRemoteMediaClient.instance.playerPosition;
    final target = _seekTarget;
    if (target == null) return actual;
    if (DateTime.now().isBefore(_seekDeadline) &&
        (actual - target).abs() > const Duration(seconds: 2)) return target;
    _seekTarget = null;
    return actual;
  }
  double get volume => GoogleCastSessionManager.instance.currentSession?.currentDeviceVolume ?? 0;
  void setVolume(double value) =>
      GoogleCastSessionManager.instance.setDeviceVolume(value.clamp(0.0, 1.0));
  Future<void> seekBy(Duration delta, PulseAudioHandler handler) {
    var next = (isConnected ? position : handler.player.position) + delta;
    final length = handler.mediaItem.value?.duration;
    if (next < Duration.zero) next = Duration.zero;
    if (length != null && next > length) next = length;
    return seek(next, handler);
  }

  bool get isConnected => GoogleCastSessionManager.instance.connectionState == GoogleCastConnectState.connected;
  Duration get lastRemotePosition => _lastRemotePosition;

  Future<void> initialize() async {
    if (!Platform.isAndroid) return;
    GoogleCastContext.instance.setSharedInstanceWithOptions(
      GoogleCastOptionsAndroid(
        appId: GoogleCastDiscoveryCriteria.kDefaultApplicationId,
        // Audio should continue on the receiver when Pulse is backgrounded.
        suspendSessionsWhenBackgrounded: false,
        stopCastingOnAppTerminated: false,
      ),
    );
    _sessionSubscription ??= GoogleCastSessionManager.instance.currentSessionStream.listen((session) {
      final state = session?.connectionState ??
          GoogleCastSessionManager.instance.connectionState;
      if (state == GoogleCastConnectState.disconnected &&
          !_disconnecting && _handler != null) {
        unawaited(_recoverAfterSessionEnd());
      }
    });
  }

  Future<void> castTrack(Track track, PulseAudioHandler handler) =>
      castQueue([track], 0, handler);

  Future<void> castVideo(
    VideoTrack video,
    PulseAudioHandler handler, {
    Duration startPosition = Duration.zero,
  }) async {
    if (!isConnected) throw StateError('Connect to a Cast device first.');
    // The remote video becomes the active output; never leave phone audio
    // playing underneath it.
    await handler.player.pause();
    ++_queueLoadGeneration;
    _handler = handler;
    _activeVideoId = video.id;
    _lastRemoteContentId = video.id;
    _lastRemotePosition = startPosition;
    _tracksById.clear();
    await _ensureServer();
    final host = _host;
    final server = _server;
    if (host == null || server == null) {
      throw StateError('Pulse could not start its local casting bridge.');
    }
    _videosById[video.id] = video;
    final mediaUrl = Uri(
      scheme: 'http',
      host: host,
      port: server.port,
      path: '/pulse-video',
      queryParameters: {'id': video.id, 'k': _token},
    );
    final lower = video.path.toLowerCase();
    final mime = lower.endsWith('.webm')
        ? 'video/webm'
        : lower.endsWith('.mov')
            ? 'video/quicktime'
            : 'video/mp4';
    await GoogleCastRemoteMediaClient.instance.loadMedia(
      GoogleCastMediaInformation(
        contentId: video.id,
        contentUrl: mediaUrl,
        streamType: CastMediaStreamType.buffered,
        contentType: mime,
        duration: video.durationMs > 0
            ? Duration(milliseconds: video.durationMs)
            : null,
        metadata: GoogleCastMovieMediaMetadata(title: video.title),
      ),
      autoPlay: true,
      playPosition: startPosition,
    );
    handler.mediaItem.add(MediaItem(
      id: video.id,
      title: video.title,
      duration: video.durationMs > 0 ? Duration(milliseconds: video.durationMs) : null,
    ));
    _watchRemoteMedia(handler);
  }

  Future<void> castQueue(
    List<Track> tracks,
    int initialIndex,
    PulseAudioHandler handler, {
    Duration startPosition = Duration.zero,
  }) async {
    if (tracks.isEmpty || initialIndex < 0 || initialIndex >= tracks.length) {
      throw ArgumentError('A valid casting queue is required.');
    }
    // A new selection replaces the receiver's entire previous queue. Assign
    // a generation before asynchronous preparation so rapid selections are
    // applied in tap order: only the newest request may reach queueLoadItems.
    final generation = ++_queueLoadGeneration;
    _handler = handler;
    _activeVideoId = null;
    _lastRemoteContentId = tracks[initialIndex].id;
    _lastRemotePosition = startPosition;

    // Mirror the local player's effective shuffle order on the receiver.
    // Rotate it so the selected/current item is first, while retaining IDs
    // so receiver status can still map back to the original local queue.
    final shuffleEnabled = handler.player.shuffleModeEnabled;
    final orderedIndices = buildCastQueueOrder(
      tracks.length,
      initialIndex,
      shuffleEnabled: shuffleEnabled,
      shuffleIndices: handler.player.shuffleIndices,
    );
    final remoteTracks = orderedIndices.map((index) => tracks[index]).toList();
    final remoteStartIndex = shuffleEnabled ? 0 : initialIndex;

    _tracksById
      ..clear()
      ..addEntries(tracks.map((track) => MapEntry(track.id, track)));
    await _ensureServer();
    final host = _host;
    final server = _server;
    if (host == null || server == null) {
      throw StateError('Pulse could not start its local casting bridge.');
    }

    final activeTrack = remoteTracks[remoteStartIndex];
    final activeMime = activeTrack.videoId != null && !activeTrack.isDownloaded
        ? await handler.youtube.resolveAudioMimeType(activeTrack.videoId!)
        : null;
    if (generation != _queueLoadGeneration || !isConnected) return;
    final items = remoteTracks.asMap().entries.map((entry) {
      final track = entry.value;
      final ext = (track.downloadPath ?? track.path).toLowerCase();
      final mime = entry.key == initialIndex && activeMime != null
          ? activeMime
          : track.videoId != null && !track.isDownloaded
              ? 'audio/mp4'
          : ext.endsWith('.m4a') || ext.endsWith('.mp4')
              ? 'audio/mp4'
              : ext.endsWith('.flac')
                  ? 'audio/flac'
                  : ext.endsWith('.ogg') || ext.endsWith('.opus')
                      ? 'audio/ogg'
                      : ext.endsWith('.wav')
                          ? 'audio/wav'
                          : 'audio/mpeg';
      final artwork = Uri.tryParse(track.displayArtworkUri ?? '');
      final remoteArtwork = artwork != null &&
          (artwork.scheme == 'https' || artwork.scheme == 'http');
      // Local tracks may have their only cover embedded in the audio file.
      // Always expose the local artwork endpoint for them so the receiver
      // can request extracted artwork even when MediaStore has no album URI.
      final artworkUrl = remoteArtwork
          ? artwork
          : track.videoId == null || track.isDownloaded
              ? Uri(
                  scheme: 'http',
                  host: host,
                  port: server.port,
                  path: '/pulse-artwork',
                  queryParameters: {'id': track.id, 'k': _token}
                )
              : null;
      final images = artworkUrl == null
          ? <GoogleCastImage>[]
          : [GoogleCastImage(url: artworkUrl, height: 512, width: 512)];
      final mediaUrl = Uri(
        scheme: 'http',
        host: host,
        port: server.port,
        path: '/pulse-audio',
        queryParameters: {'id': track.id, 'k': _token}
      );
      return GoogleCastQueueItem(
        mediaInformation: GoogleCastMediaInformation(
          contentId: track.id,
          contentUrl: mediaUrl,
          streamType: CastMediaStreamType.buffered,
          contentType: mime,
          duration: track.durationMs > 0
              ? Duration(milliseconds: track.durationMs)
              : null,
          metadata: GoogleCastMusicMediaMetadata(
            title: track.title,
            artist: track.artist,
            images: images,
          ),
        ),
      );
    }).toList();

    if (generation != _queueLoadGeneration || !isConnected) return;
    // queueLoadItems is Cast's queue-replacement operation (not an append):
    // the receiver discards its previous queue and starts at initialIndex.
    await GoogleCastRemoteMediaClient.instance.queueLoadItems(
      items,
      options: GoogleCastQueueLoadOptions(
        startIndex: remoteStartIndex,
        playPosition: startPosition,
        repeatMode: switch (handler.player.loopMode) {
          LoopMode.one => GoogleCastMediaRepeatMode.single,
          LoopMode.all when shuffleEnabled => GoogleCastMediaRepeatMode.allAndShuffle,
          LoopMode.all => GoogleCastMediaRepeatMode.all,
          _ => GoogleCastMediaRepeatMode.off,
        },
      ),
    );
    if (generation != _queueLoadGeneration) return;
    _watchRemoteMedia(handler);
    final initialTrack = tracks[initialIndex];
    if (handler.mediaItem.value?.id != initialTrack.id) {
      handler.mediaItem.add(initialTrack.toMediaItem());
    }
    // Keep the phone's decoder paused without routing this pause back to
    // the Cast receiver. The receiver owns playback for the active session.
    await handler.player.pause();
  }

  void _watchRemoteMedia(PulseAudioHandler handler) {
    _mediaStatusSubscription?.cancel();
    _remotePositionTimer?.cancel();

    void publishRemoteState(dynamic status) {
      final contentId = status?.mediaInformation?.contentId;
      _lastRemoteContentId = contentId as String?;
      _lastRemotePosition = GoogleCastRemoteMediaClient.instance.playerPosition;
      final track = contentId == null ? null : _tracksById[contentId];
      if (track != null && handler.mediaItem.value?.id != track.id) {
        unawaited(handler.publishTrackMetadata(track));
      }
      _lastPosition = GoogleCastRemoteMediaClient.instance.playerPosition;
      _lastRemotePosition = _lastPosition;
      final index = contentId == null
          ? null
          : handler.queuedTracks.indexWhere((item) => item.id == contentId);
      if (index != null && index >= 0) _lastIndex = index;
      handler.publishCastPlaybackState(
        playing: status?.playerState == CastMediaPlayerState.playing ||
            status?.playerState == CastMediaPlayerState.buffering,
        position: _lastPosition,
        queueIndex: index != null && index >= 0 ? index : null,
      );
    }

    _mediaStatusSubscription =
        GoogleCastRemoteMediaClient.instance.mediaStatusStream.listen(
      publishRemoteState,
    );

    // Mirror queue edits and local repeat/shuffle changes while the receiver
    // is active. A short debounce coalesces the several streams emitted by
    // one player action into a single receiver queue replacement.
    _queueSubscription?.cancel();
    _loopModeSubscription?.cancel();
    _shuffleModeSubscription?.cancel();
    _queueSubscription = handler.queue.stream.skip(1).listen(
      (_) => _scheduleQueueModeSync(handler),
    );
    _loopModeSubscription = handler.player.loopModeStream.skip(1).listen(
      (_) => _scheduleQueueModeSync(handler),
    );
    _shuffleModeSubscription =
        handler.player.shuffleModeEnabledStream.skip(1).listen(
      (_) => _scheduleQueueModeSync(handler),
    );
    _shuffleIndicesSubscription =
        handler.player.shuffleIndicesStream.skip(1).listen(
      (_) => _scheduleQueueModeSync(handler),
    );

    // Cast position streams are not guaranteed to emit at a steady cadence
    // on every receiver. Publish a regular snapshot to AudioService so the
    // phone's Now Playing UI, notification and lock-screen controls stay live.
    _remotePositionTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) {
        if (!isConnected) {
          if (++_lostTicks == 6) unawaited(_returnToPhone(handler, play: false));
          return;
        }
        _lostTicks = 0;
        publishRemoteState(GoogleCastRemoteMediaClient.instance.mediaStatus);
      },
    );
    publishRemoteState(GoogleCastRemoteMediaClient.instance.mediaStatus);
  }
  void _scheduleQueueModeSync(PulseAudioHandler handler) {
    if (!isConnected || _activeVideoId != null) return;
    _queueModeSyncTimer?.cancel();
    _queueModeSyncTimer = Timer(const Duration(milliseconds: 250), () {
      unawaited(_syncRemoteQueue(handler).catchError((_) {}));
    });
  }

  Future<void> _syncRemoteQueue(PulseAudioHandler handler) async {
    if (!isConnected || _activeVideoId != null) return;
    final tracks = handler.queuedTracks;
    if (tracks.isEmpty) {
      await stopOnCast();
      _tracksById.clear();
      return;
    }
    final remoteId = GoogleCastRemoteMediaClient.instance.mediaStatus
        ?.mediaInformation?.contentId ?? _lastRemoteContentId;
    final foundIndex = remoteId == null
        ? -1
        : tracks.indexWhere((track) => track.id == remoteId);
    final index = foundIndex >= 0
        ? foundIndex
        : (handler.currentIndex ?? 0).clamp(0, tracks.length - 1).toInt();
    final position = foundIndex >= 0 ? this.position : Duration.zero;
    await castQueue(tracks, index, handler, startPosition: position);
  }

  /// Starts or resumes playback on the currently connected receiver.
  Future<void> playOnCast(PulseAudioHandler handler) async {
    if (!isConnected) return;
    final status = GoogleCastRemoteMediaClient.instance.mediaStatus;
    final remoteId = status?.mediaInformation?.contentId;
    final remotePosition = GoogleCastRemoteMediaClient.instance.playerPosition;
    // A stopped receiver needs media loaded again; Play alone cannot restart
    // a Cast session whose player state has returned to IDLE.
    if (_activeVideoId != null) {
      final video = _videosById[_activeVideoId];
      if (remoteId == _activeVideoId &&
          status?.playerState != CastMediaPlayerState.idle) {
        await GoogleCastRemoteMediaClient.instance.play();
      } else if (video != null) {
        await castVideo(video, handler, startPosition: remotePosition);
        return;
      }
      handler.publishCastPlaybackState(
        playing: true,
        position: GoogleCastRemoteMediaClient.instance.playerPosition,
      );
      return;
    }
    if (_tracksById.isEmpty || remoteId == null ||
        status?.playerState == CastMediaPlayerState.idle) {
      final tracks = handler.queuedTracks;
      final index = handler.playbackState.value.queueIndex ?? handler.currentIndex ?? 0;
      if (tracks.isNotEmpty && index >= 0 && index < tracks.length) {
        await castQueue(
          tracks, index, handler,
          startPosition: remoteId == null ? handler.player.position : remotePosition,
        );
      }
      return;
    }
    await GoogleCastRemoteMediaClient.instance.play();
    handler.publishCastPlaybackState(
      playing: true,
      position: GoogleCastRemoteMediaClient.instance.playerPosition,
    );
  }

  /// Pauses the receiver without touching the phone's already-paused decoder.
  Future<void> pauseOnCast() async {
    if (!isConnected) return;
    await GoogleCastRemoteMediaClient.instance.pause();
    _handler?.publishCastPlaybackState(
      playing: false,
      position: GoogleCastRemoteMediaClient.instance.playerPosition,
    );
  }

  /// Seeks the active receiver. Kept separate from the local player seek so
  /// audio_service and in-app controls share the same routing behavior.
  Future<void> seekOnCast(Duration position) async {
    if (!isConnected) return;
    _seekTarget = position;
    _seekDeadline = DateTime.now().add(const Duration(seconds: 4));
    final handler = _handler;
    if (handler != null) {
      handler.publishCastPlaybackState(
        playing: handler.playbackState.value.playing,
        position: position,
      );
    }
    await GoogleCastRemoteMediaClient.instance.seek(
      GoogleCastMediaSeekOption(position: position),
    );
  }

  Future<void> stopOnCast() async {
    if (!isConnected) return;
    await GoogleCastRemoteMediaClient.instance.stop();
    _handler?.publishCastPlaybackState(
      playing: false,
      position: GoogleCastRemoteMediaClient.instance.playerPosition,
    );
  }

  Future<void> togglePlayback(PulseAudioHandler handler) async {
    if (!isConnected) {
      await handler.toggle();
      return;
    }
    final remoteId = GoogleCastRemoteMediaClient.instance.mediaStatus
        ?.mediaInformation?.contentId;
    if (remoteId == null) {
      await playOnCast(handler);
      return;
    }
    final state = GoogleCastRemoteMediaClient.instance.mediaStatus?.playerState;
    if (state == CastMediaPlayerState.playing) {
      await pauseOnCast();
    } else {
      await playOnCast(handler);
    }
  }

  Future<void> seek(Duration position, PulseAudioHandler handler) async {
    if (!isConnected) {
      await handler.seek(position);
      return;
    }
    await seekOnCast(position);
  }

  Future<void> skipNext(PulseAudioHandler handler) async {
    if (isConnected) {
      await GoogleCastRemoteMediaClient.instance.queueNextItem();
    } else {
      await handler.skipToNext();
    }
  }

  Future<void> skipPrevious(PulseAudioHandler handler) async {
    if (!isConnected) {
      await handler.skipToPrevious();
      return;
    }
    if (position >
        const Duration(seconds: 3)) {
      await seek(Duration.zero, handler);
    } else {
      await GoogleCastRemoteMediaClient.instance.queuePrevItem();
    }
  }

  Future<void> _ensureServer() async {
    // Refresh the active interface address when the phone changes Wi-Fi.
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    final wifiInterfaces = interfaces.where((interface) {
      final name = interface.name.toLowerCase();
      return name.contains('wlan') || name.contains('wifi');
    }).toList();
    final preferredInterfaces = wifiInterfaces.isNotEmpty
        ? wifiInterfaces
        : interfaces;
    final addresses = preferredInterfaces
        .expand((interface) => interface.addresses)
        .where((address) => !address.isLoopback)
        .toList();
    if (addresses.isEmpty) {
      throw StateError('Connect this phone and TV to the same Wi-Fi network.');
    }
    _host = addresses.first.address;
    if (_server != null) return;
    _http = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _server!.listen(_serveRequest, onError: (_) {});
  }

  Future<void> _serveRequest(HttpRequest request) async {
    final response = request.response;
    try {
      final trackId = request.uri.queryParameters['id'];
      final track = trackId == null ? null : _tracksById[trackId];
      final video = trackId == null ? null : _videosById[trackId];
      final handler = _handler;
      if (request.uri.queryParameters['k'] != _token) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }
      if (request.uri.path == '/pulse-video' && video != null) {
        await _serveVideo(response, request, video);
        return;
      }
      if (track == null || handler == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      if (request.uri.path == '/pulse-artwork') {
        await _serveArtwork(response, track);
        return;
      }
      if (request.uri.path != '/pulse-audio') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (track.videoId != null && !track.isDownloaded) {
        final source = await handler.youtube.resolveAudioUri(track.videoId!);
        final upstreamRequest = await _http!.getUrl(source);
        upstreamRequest.headers.set(
          HttpHeaders.userAgentHeader,
          'com.google.android.youtube/20.10.38',
        );
        upstreamRequest.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        if (range != null) upstreamRequest.headers.set(HttpHeaders.rangeHeader, range);
        final upstream = await upstreamRequest.close();
        response.statusCode = upstream.statusCode;
        _copyHeader(upstream, response, HttpHeaders.contentTypeHeader);
        _copyHeader(upstream, response, HttpHeaders.contentLengthHeader);
        _copyHeader(upstream, response, HttpHeaders.contentRangeHeader);
        _copyHeader(upstream, response, HttpHeaders.acceptRangesHeader);
        await upstream.pipe(response);
        return;
      }

      final rawPath = track.downloadPath ?? track.path;
      final fileUri = Uri.tryParse(rawPath);
      final resolvedPath = fileUri?.scheme == 'content'
          ? (_preparedFiles[rawPath] ??= await const MethodChannel('com.pulse/media').invokeMethod<String>(
              'copyForCast', {'uri': rawPath}) ?? '')
          : fileUri?.scheme == 'file'
              ? fileUri!.toFilePath()
              : rawPath;
      if (resolvedPath == null || resolvedPath.isEmpty) {
        throw StateError('Could not prepare this local track for casting.');
      }
      final file = File(resolvedPath);
      if (!await file.exists()) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final ext = rawPath.toLowerCase();
      final localMime = ext.endsWith('.m4a') || ext.endsWith('.mp4')
          ? 'audio/mp4'
          : ext.endsWith('.flac')
              ? 'audio/flac'
              : ext.endsWith('.ogg') || ext.endsWith('.opus')
                  ? 'audio/ogg'
                  : ext.endsWith('.wav')
                      ? 'audio/wav'
                      : 'audio/mpeg';
      await _sendFile(request, file, localMime);
    } catch (_) {
      try {
        response.statusCode = HttpStatus.badGateway;
        await response.close();
      } catch (_) {}
    }
  }


  Future<void> _serveVideo(
    HttpResponse response,
    HttpRequest request,
    VideoTrack video,
  ) async {
    final raw = video.path;
    final uri = Uri.tryParse(raw);
    final path = uri?.scheme == 'content'
        ? (_preparedFiles['video:$raw'] ??= await const MethodChannel('com.pulse/media')
            .invokeMethod<String>('copyForCast', {'uri': raw}) ?? '')
        : uri?.scheme == 'file'
            ? uri!.toFilePath()
            : raw;
    final file = File(path);
    if (path.isEmpty || !await file.exists()) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final lower = path.toLowerCase();
    await _sendFile(
      request,
      file,
      lower.endsWith('.webm')
          ? 'video/webm'
          : lower.endsWith('.mov')
              ? 'video/quicktime'
              : 'video/mp4',
    );
  }

  Future<void> _sendFile(HttpRequest request, File file, String mime) async {
    final response = request.response;
    final length = await file.length();
    final header = request.headers.value(HttpHeaders.rangeHeader);
    final range = parseByteRange(header, length);
    if (range == null) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
      await response.close();
      return;
    }
    final (start, end) = range;
    if (header != null) {
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$length');
    }
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.contentType = ContentType.parse(mime);
    response.headers.contentLength = end - start + 1;
    if (request.method != 'HEAD') {
      await response.addStream(file.openRead(start, end + 1));
    }
    await response.close();
  }

  Future<void> _serveArtwork(HttpResponse response, Track track) async {
    // Use the same native artwork resolver as the library UI. It checks
    // MediaStore artwork, thumbnails and finally the cover embedded in
    // the actual audio file (including downloaded M4A covr atoms).
    final bytes = await MediaCatalog().loadArtwork(
      track.artworkUri,
      mediaUri: track.downloadPath ?? track.path,
    );
    if (bytes != null && bytes.isNotEmpty) {
      final isPng = bytes.length > 8 && bytes[0] == 0x89 &&
          bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47;
      response.headers.contentType = ContentType.parse(isPng ? 'image/png' : 'image/jpeg');
      response.headers.set(HttpHeaders.cacheControlHeader, 'public, max-age=3600');
      response.headers.contentLength = bytes.length;
      response.add(bytes);
      await response.close();
      return;
    }

    // Retain a direct-file fallback for sidecar artwork if native extraction
    // is unavailable on a device or for a particular audio container.
    final raw = track.artworkUri;
    final uri = raw == null ? null : Uri.tryParse(raw);
    final cacheKey = 'artwork:$raw';
    final path = uri?.scheme == 'content'
        ? (_preparedFiles[cacheKey] ??= await const MethodChannel('com.pulse/media').invokeMethod<String>('copyForCast', {'uri': raw}) ?? '')
        : uri?.scheme == 'file'
            ? uri!.toFilePath()
            : (uri?.scheme == null ? raw : null);
    if (path == null || path.isEmpty) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final file = File(path);
    if (!await file.exists()) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final lower = path.toLowerCase();
    final mime = lower.endsWith('.webp')
        ? 'image/webp'
        : lower.endsWith('.png')
            ? 'image/png'
            : lower.endsWith('.gif')
                ? 'image/gif'
                : lower.endsWith('.avif')
                    ? 'image/avif'
                    : 'image/jpeg';
    response.headers.contentType = ContentType.parse(mime);
    response.headers.set(HttpHeaders.cacheControlHeader, 'public, max-age=3600');
    response.headers.contentLength = await file.length();
    await response.addStream(file.openRead());
    await response.close();
  }
  void _copyHeader(HttpClientResponse source, HttpResponse target, String name) {
    final value = source.headers.value(name);
    if (value != null) target.headers.set(name, value);
  }

  Future<void> disconnect() async {
    final handler = _handler;
    if (isConnected) _lastPosition = position;
    _remotePositionTimer?.cancel();
    _remotePositionTimer = null;
    _disconnecting = true;
    try {
      await GoogleCastSessionManager.instance.endSessionAndStopCasting();
      if (handler != null) await _returnToPhone(handler, play: true);
    } finally {
      _disconnecting = false;
    }
  }

  Future<void> _returnToPhone(PulseAudioHandler handler, {required bool play}) async {
    if (_recoveringSession) return;
    _recoveringSession = true;
    try {
      final wasAudio = _activeVideoId == null && _tracksById.isNotEmpty;
      final resumeAt = _lastPosition;
      final index = _lastIndex ??
          handler.playbackState.value.queueIndex ??
          handler.currentIndex;
      _remotePositionTimer?.cancel();
      _remotePositionTimer = null;
      await _mediaStatusSubscription?.cancel();
      _mediaStatusSubscription = null;
      await _queueSubscription?.cancel();
      _queueSubscription = null;
      await _loopModeSubscription?.cancel();
      _loopModeSubscription = null;
      await _shuffleModeSubscription?.cancel();
      _shuffleModeSubscription = null;
      await _shuffleIndicesSubscription?.cancel();
      _shuffleIndicesSubscription = null;
      _queueModeSyncTimer?.cancel();
      _queueModeSyncTimer = null;
      _tracksById.clear();
      _videosById.clear();
      _activeVideoId = null;
      _handler = null;
      _seekTarget = null;
      _lastIndex = null;
      _lostTicks = 0;
      // The video screen resumes its own decoder from lastRemotePosition.
      final tracks = handler.queuedTracks;
      if (wasAudio && tracks.isNotEmpty) {
        final safeIndex = (index ?? 0).clamp(0, tracks.length - 1).toInt();
        await handler.restoreTracks(
          tracks,
          safeIndex,
          initialPosition: resumeAt,
          shuffleEnabled: handler.player.shuffleModeEnabled,
          loopMode: handler.player.loopMode,
        );
        if (play) await handler.play();
      }
      _lastRemoteContentId = null;
      _lastRemotePosition = Duration.zero;
    } finally {
      _recoveringSession = false;
    }
  }

  Future<void> _recoverAfterSessionEnd() async {
    if (_recoveringSession || _disconnecting || isConnected) return;
    _recoveringSession = true;
    final handler = _handler;
    final wasVideo = _activeVideoId != null;
    final tracks = handler?.queuedTracks ?? const <Track>[];
    final remotePosition = _lastRemotePosition;
    final remoteContentId = _lastRemoteContentId;
    try {
      await _mediaStatusSubscription?.cancel();
      _mediaStatusSubscription = null;
      await _queueSubscription?.cancel();
      _queueSubscription = null;
      await _loopModeSubscription?.cancel();
      _loopModeSubscription = null;
      await _shuffleModeSubscription?.cancel();
      _shuffleModeSubscription = null;
      _queueModeSyncTimer?.cancel();
      _queueModeSyncTimer = null;
      _remotePositionTimer?.cancel();
      _remotePositionTimer = null;
      if (!wasVideo && handler != null && tracks.isNotEmpty) {
        final foundIndex = remoteContentId == null
            ? -1
            : tracks.indexWhere((track) => track.id == remoteContentId);
        final index = foundIndex >= 0
            ? foundIndex
            : (handler.playbackState.value.queueIndex ?? handler.currentIndex ?? 0)
                .clamp(0, tracks.length - 1)
                .toInt();
        await handler.restoreTracks(
          tracks,
          index,
          initialPosition: remotePosition,
          shuffleEnabled: handler.player.shuffleModeEnabled,
          loopMode: handler.player.loopMode,
        );
        await handler.play();
      }
      _tracksById.clear();
      _videosById.clear();
      _activeVideoId = null;
      _handler = null;
      _lastRemoteContentId = null;
    } finally {
      _recoveringSession = false;
    }
  }

  Future<void> dispose() async {
    await _mediaStatusSubscription?.cancel();
    _mediaStatusSubscription = null;
    await _queueSubscription?.cancel();
    _queueSubscription = null;
    await _loopModeSubscription?.cancel();
    _loopModeSubscription = null;
    await _shuffleModeSubscription?.cancel();
    _shuffleModeSubscription = null;
    await _shuffleIndicesSubscription?.cancel();
    _shuffleIndicesSubscription = null;
    await _sessionSubscription?.cancel();
    _sessionSubscription = null;
    _remotePositionTimer?.cancel();
    _remotePositionTimer = null;
    _queueModeSyncTimer?.cancel();
    _queueModeSyncTimer = null;
    await _server?.close(force: true);
    _server = null;
    _http?.close(force: true);
    _http = null;
    _host = null;
    _tracksById.clear();
    _videosById.clear();
    _preparedFiles.clear();
    _handler = null;
    _activeVideoId = null;
  }
}

/// Returns original queue indices in the order to send to Cast.
/// When shuffle is active, the currently selected item is rotated to the
/// front and every valid local index appears exactly once.
List<int> buildCastQueueOrder(
  int trackCount,
  int currentIndex, {
  required bool shuffleEnabled,
  List<int> shuffleIndices = const [],
}) {
  if (trackCount <= 0 || currentIndex < 0 || currentIndex >= trackCount) {
    throw ArgumentError('A valid queue length and current index are required.');
  }
  if (!shuffleEnabled) {
    return List<int>.generate(trackCount, (index) => index);
  }
  final order = <int>[];
  for (final index in shuffleIndices) {
    if (index >= 0 && index < trackCount && !order.contains(index)) {
      order.add(index);
    }
  }
  for (var index = 0; index < trackCount; index++) {
    if (!order.contains(index)) order.add(index);
  }
  final pivot = order.indexOf(currentIndex);
  return <int>[...order.skip(pivot), ...order.take(pivot)];
}

/// Inclusive byte bounds for one HTTP Range header, or null when invalid.
(int, int)? parseByteRange(String? header, int length) {
  if (length <= 0) return null;
  if (header == null) return (0, length - 1);
  final value = header.trim();
  if (!value.startsWith('bytes=')) return null;
  final spec = value.substring(6);
  final dash = spec.indexOf('-');
  if (dash < 0 || spec.indexOf('-', dash + 1) >= 0) return null;
  final fromText = spec.substring(0, dash);
  final toText = spec.substring(dash + 1);
  if (fromText.isEmpty) {
    final suffix = int.tryParse(toText);
    if (suffix == null || suffix <= 0) return null;
    return (suffix >= length ? 0 : length - suffix, length - 1);
  }
  final start = int.tryParse(fromText);
  final requestedEnd = toText.isEmpty ? null : int.tryParse(toText);
  if (start == null || start >= length ||
      (toText.isNotEmpty && (requestedEnd == null || requestedEnd < start))) {
    return null;
  }
  return (start, requestedEnd == null || requestedEnd >= length
      ? length - 1
      : requestedEnd);
}
