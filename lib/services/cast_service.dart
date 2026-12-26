import 'dart:async';
import 'dart:io';

import 'package:flutter_chrome_cast/flutter_chrome_cast.dart';
import 'package:flutter/services.dart';

import '../models/track.dart';
import 'music_handler.dart';

/// Google Cast sender plus a small LAN media bridge. The receiver fetches
/// media from the phone, so local files and YouTube streams use the same URL
/// shape and YouTube's extractor User-Agent/range handling stays on-device.
class PulseCastService {
  PulseCastService._();
  static final PulseCastService instance = PulseCastService._();

  HttpServer? _server;
  HttpClient? _http;
  String? _host;
  Track? _activeTrack;
  String _activeMime = 'audio/mpeg';
  PulseAudioHandler? _handler;

  Future<void> initialize() async {
    if (!Platform.isAndroid) return;
    GoogleCastContext.instance.setSharedInstanceWithOptions(
      GoogleCastOptionsAndroid(
        appId: GoogleCastDiscoveryCriteria.kDefaultApplicationId,
        stopCastingOnAppTerminated: false,
      ),
    );
    GoogleCastDiscoveryManager.instance.startDiscovery();
  }

  Future<void> castTrack(Track track, PulseAudioHandler handler) async {
    _handler = handler;
    _activeTrack = track;
    await _ensureServer();
    final host = _host;
    final server = _server;
    if (host == null || server == null) {
      throw StateError('Pulse could not start its local casting bridge.');
    }

    final ext = (track.downloadPath ?? track.path).toLowerCase();
    final mime = track.videoId != null && !track.isDownloaded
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
    _activeMime = mime;
    final artwork = Uri.tryParse(track.artworkUri ?? '');
    final images = artwork != null &&
            (artwork.scheme == 'https' || artwork.scheme == 'http')
        ? [GoogleCastImage(url: artwork, height: 512, width: 512)]
        : <GoogleCastImage>[];

    await GoogleCastRemoteMediaClient.instance.loadMedia(
      GoogleCastMediaInformation(
        contentId: track.id,
        contentUrl: Uri.parse('http://$host:${server.port}/pulse-audio'),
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
      autoPlay: true,
      playPosition: handler.player.position,
    );
    await handler.pause();
  }

  Future<void> _ensureServer() async {
    if (_server != null && _host != null) return;
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    final addresses = interfaces
        .expand((interface) => interface.addresses)
        .where((address) => !address.isLoopback)
        .toList();
    if (addresses.isEmpty) {
      throw StateError('Connect this phone and TV to the same Wi-Fi network.');
    }
    _host = addresses.first.address;
    _http = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _server!.listen(_serveRequest, onError: (_) {});
  }

  Future<void> _serveRequest(HttpRequest request) async {
    final response = request.response;
    try {
      final track = _activeTrack;
      final handler = _handler;
      if (request.uri.path != '/pulse-audio' || track == null || handler == null) {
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
          ? await const MethodChannel('com.pulse/media').invokeMethod<String>(
              'copyForCast', {'uri': rawPath})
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
      final length = await file.length();
      var start = 0;
      var end = length - 1;
      if (range != null) {
        final match = RegExp(r'bytes=(\d*)-(\d*)').firstMatch(range);
        if (match == null) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
          await response.close();
          return;
        }
        if (match[1]!.isNotEmpty) start = int.parse(match[1]!);
        if (match[2]!.isNotEmpty) end = int.parse(match[2]!);
        if (start >= length || end < start) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
          await response.close();
          return;
        }
        end = end.clamp(0, length - 1);
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$length',
        );
      }
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      response.headers.contentLength = end - start + 1;
      response.headers.contentType = ContentType.parse(_activeMime);
      await response.addStream(file.openRead(start, end + 1));
      await response.close();
    } catch (_) {
      try {
        response.statusCode = HttpStatus.badGateway;
        await response.close();
      } catch (_) {}
    }
  }

  void _copyHeader(HttpClientResponse source, HttpResponse target, String name) {
    final value = source.headers.value(name);
    if (value != null) target.headers.set(name, value);
  }

  Future<void> disconnect() async {
    await GoogleCastSessionManager.instance.endSessionAndStopCasting();
    _activeTrack = null;
  }

  Future<void> dispose() async {
    await _server?.close(force: true);
    _server = null;
    _http?.close(force: true);
    _http = null;
    _host = null;
  }
}
