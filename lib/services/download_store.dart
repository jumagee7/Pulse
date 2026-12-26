import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/track.dart';
import 'youtube_service.dart';
import 'mp4_tagger.dart';
import 'youtube_title_parser.dart';

/// A persisted record of one downloaded track.
class _DownloadEntry {
  const _DownloadEntry({
    required this.title,
    required this.artist,
    required this.durationMs,
    required this.path,
    required this.artworkPath,
    required this.artworkUri,
    required this.downloadedAt,
  });

  final String title;
  final String artist;
  final int durationMs;
  final String path;
  final String? artworkPath;
  final String? artworkUri;
  final int downloadedAt;

  Map<String, Object?> toJson() => {
    'title': title,
    'artist': artist,
    'durationMs': durationMs,
    'path': path,
    'artworkPath': artworkPath,
    'artworkUri': artworkUri,
    'downloadedAt': downloadedAt,
  };

  factory _DownloadEntry.fromJson(Map<String, dynamic> json) => _DownloadEntry(
    title: json['title'] as String? ?? '',
    artist: json['artist'] as String? ?? '',
    durationMs: json['durationMs'] as int? ?? 0,
    path: json['path'] as String? ?? '',
    artworkPath: json['artworkPath'] as String?,
    artworkUri: json['artworkUri'] as String?,
    downloadedAt: json['downloadedAt'] as int? ?? 0,
  );
}

/// A live download exposed to the Discover progress UI.
class DownloadTask {
  const DownloadTask({
    required this.track,
    required this.progress,
    required this.receivedBytes,
    required this.totalBytes,
  });

  final Track track;
  final double progress;
  final int receivedBytes;
  final int? totalBytes;
}

/// Downloads YouTube tracks to app-private storage so they play offline.
///
/// Audio is saved under `downloads/` in the app documents directory, artwork
/// is downloaded alongside and embedded into MP4 files as a `covr` atom (see
/// [Mp4Tagger]). The index is persisted in SharedPreferences; entries whose
/// files disappeared are dropped on [load].
class DownloadStore extends ChangeNotifier {
  DownloadStore({required this.youtube});

  static const _prefsKey = 'pulse.downloads.v1';

  // Keep recent download diagnostics in memory so they are included in the
  // in-app diagnostics export, not only the Flutter debug console.
  static final List<String> _diagnosticLog = <String>[];

  static List<String> get diagnostics =>
      List<String>.unmodifiable(_diagnosticLog);

  static void clearDiagnostics() => _diagnosticLog.clear();

  static void _recordDiagnostic(String message) {
    final line = '${DateTime.now().toIso8601String()} $message';
    _diagnosticLog.add(line);
    if (_diagnosticLog.length > 120) _diagnosticLog.removeAt(0);
    debugPrint(message);
  }

  final YoutubeService youtube;
  final HttpClient _http = HttpClient()..autoUncompress = false;
  final Map<String, _DownloadEntry> _entries = {};
  final Set<String> _downloading = {};
  final Map<String, double> _progress = {};
  final Map<String, Track> _activeTracks = {};

  List<DownloadTask> get activeDownloads => [
    for (final entry in _activeTracks.entries)
      DownloadTask(
        track: entry.value,
        progress: _progress[entry.key] ?? 0,
        receivedBytes: _receivedBytes[entry.key] ?? 0,
        totalBytes: _totalBytes[entry.key],
      ),
  ];
  final Map<String, int> _receivedBytes = {};
  final Map<String, int?> _totalBytes = {};
  Directory? _directory;
  bool _loaded = false;
  Future<void>? _loadingFuture;

  bool get isLoaded => _loaded;

  /// Loads the persisted index. Safe to call multiple times; failures (e.g.
  /// missing plugin in tests) leave the store empty but functional.
  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loadingFuture ??= _load();
  }

  Future<void> _load() async {
    _loaded = true;
    try {
      final preferences = await SharedPreferences.getInstance();
      final encoded = preferences.getString(_prefsKey);
      if (encoded == null) return;
      final decoded = jsonDecode(encoded);
      if (decoded is! Map<String, dynamic>) return;
      await _downloadsDirectory();
      for (final entry in decoded.entries) {
        final videoId = entry.key;
        final data = entry.value;
        if (data is! Map<String, dynamic>) continue;
        final record = _DownloadEntry.fromJson(data);
        if (record.path.isEmpty || !await File(record.path).exists()) {
          continue;
        }
        var artworkPath = record.artworkPath;
        if (artworkPath != null && !await File(artworkPath).exists()) {
          artworkPath = null;
        }
        _entries[videoId] = _DownloadEntry(
          title: record.title,
          artist: record.artist,
          durationMs: record.durationMs,
          path: record.path,
          artworkPath: artworkPath,
          artworkUri: record.artworkUri,
          downloadedAt: record.downloadedAt,
        );
      }
      // Drop index entries whose audio file is gone.
      if (_entries.length != decoded.length) await _persist();
      notifyListeners();
    } catch (_) {
      // Store stays empty; downloads can still be attempted.
    }
  }

  bool isDownloaded(String? videoId) =>
      videoId != null && _entries.containsKey(videoId);

  bool isDownloading(String? videoId) =>
      videoId != null && _downloading.contains(videoId);

  double? progressFor(String? videoId) =>
      videoId == null ? null : _progress[videoId];

  /// Local file path for a downloaded video, or `null` when not downloaded.
  String? localPathFor(String videoId) => _entries[videoId]?.path;

  /// All downloaded tracks, newest first.
  List<Track> downloadedTracks() {
    final entries = _entries.entries.toList()
      ..sort((a, b) => b.value.downloadedAt - a.value.downloadedAt);
    return [
      for (final entry in entries)
        Track(
          id: 'yt:${entry.key}',
          title: entry.value.title,
          artist: entry.value.artist,
          path: entry.value.path,
          durationMs: entry.value.durationMs,
          artworkUri: entry.value.artworkPath != null
              ? 'file://${entry.value.artworkPath}'
              : entry.value.artworkUri,
          videoId: entry.key,
          downloadPath: entry.value.path,
        ),
    ];
  }

  /// Downloads [track] directly to disk. Interrupted transfers retain their
  /// partial file and resume from its byte offset on the next attempt.
  /// Audio is never loaded wholly into memory.
  Future<void> download(
    Track track, {
    void Function(double)? onProgress,
  }) async {
    final videoId = track.videoId;
    if (videoId == null) {
      throw ArgumentError('Only YouTube tracks can be downloaded.');
    }
    await load();
    if (_entries.containsKey(videoId) || _downloading.contains(videoId)) return;

    _recordDiagnostic('[PulseDownload][$videoId] START title="${track.title}" artist="${track.artist}"');
    final downloadStartedAt = DateTime.now();
    _downloading.add(videoId);
    _activeTracks[videoId] = track;
    _progress[videoId] = 0;
    _receivedBytes[videoId] = 0;
    notifyListeners();

    String? artworkPath;
    final artworkFuture = _downloadArtwork(track);
    File? partialFile;
    File? audioFile;
    try {
      final directory = await _downloadsDirectory();
      final m4aPartial = File('${directory.path}/$videoId.m4a.part');
      final webmPartial = File('${directory.path}/$videoId.webm.part');
      final hasM4aPartial = await m4aPartial.exists();
      final hasWebmPartial = !hasM4aPartial && await webmPartial.exists();
      var extension = hasM4aPartial
          ? 'm4a'
          : hasWebmPartial
          ? 'webm'
          : '';
      partialFile = hasM4aPartial
          ? m4aPartial
          : hasWebmPartial
          ? webmPartial
          : null;

      var offset = partialFile == null ? 0 : await partialFile.length();
      _recordDiagnostic('[PulseDownload][$videoId] storage=${directory.path} resumeBytes=$offset format=${extension.isEmpty ? "new" : extension}');
      _receivedBytes[videoId] = offset;
      String? chunkedExtension;
      try {
        chunkedExtension = await _downloadInChunks(
          videoId: videoId,
          partialFile: partialFile ?? File('${directory.path}/$videoId.chunked.part'),
          resumeOffset: offset,
          onProgress: onProgress,
        );
        if (chunkedExtension != null) {
          partialFile ??= File('${directory.path}/$videoId.chunked.part');
          extension = chunkedExtension;
        }
      } on UnsupportedError {
        chunkedExtension = null;
      }
      if (chunkedExtension != null) {
        final resolvedExtension = chunkedExtension;
        audioFile = File('${directory.path}/$videoId.$resolvedExtension');
        if (await audioFile.exists()) await audioFile.delete();
        await partialFile!.rename(audioFile.path);
        partialFile = null;
      } else {
      _recordDiagnostic('[PulseDownload][$videoId] sequential stream open offset=$offset');
      var response = await youtube.openAudioStream(
        videoId,
        offset > 0 ? offset : null,
        null,
      );
      if (offset > 0 && response.offset != offset) {
        // The origin ignored Range. Restart cleanly instead of appending a
        // complete response to the existing partial file.
        await response.stream.drain<void>();
        await partialFile!.delete();
        partialFile = null;
        offset = 0;
        _receivedBytes[videoId] = 0;
        response = await youtube.openAudioStream(videoId, null, null);
      }

      _recordDiagnostic('[PulseDownload][$videoId] stream ready contentType=${response.contentType} contentLength=${response.contentLength} sourceLength=${response.sourceLength} offset=${response.offset}');
      final isMp4 = response.contentType.toLowerCase().contains('mp4');
      final resolvedExtension = isMp4 ? 'm4a' : 'webm';
      if (extension.isNotEmpty && extension != resolvedExtension && offset > 0) {
        await response.stream.drain<void>();
        await partialFile!.delete();
        partialFile = null;
        offset = 0;
        _receivedBytes[videoId] = 0;
        response = await youtube.openAudioStream(videoId, null, null);
      }
      extension = resolvedExtension;
      audioFile = File('${directory.path}/$videoId.$extension');
      partialFile ??= File('${audioFile.path}.part');

      var totalBytes = response.sourceLength;
      if (offset == 0) totalBytes ??= response.contentLength;
      _totalBytes[videoId] = totalBytes;
      var attempt = 0;
      while (true) {
        IOSink? sink;
        try {
          sink = partialFile.openWrite(
            mode: offset > 0 ? FileMode.append : FileMode.write,
          );
          var bytesSinceNotify = 0;
          var bytesSinceProgress = 0;
          await for (final chunk in response.stream) {
            sink.add(chunk);
            offset += chunk.length;
            bytesSinceNotify += chunk.length;
            bytesSinceProgress += chunk.length;
            _receivedBytes[videoId] = offset;
            final total = _totalBytes[videoId];
            _progress[videoId] = total != null && total > 0
                ? (offset / total).clamp(0.0, 1.0)
                : 0;
            if (bytesSinceProgress >= 1024 * 1024) {
              bytesSinceProgress = 0;
              onProgress?.call(_progress[videoId]!);
            }
            if (bytesSinceNotify >= 1024 * 1024) {
              bytesSinceNotify = 0;
              notifyListeners();
            }
          }
          await sink.flush();
          await sink.close();
          sink = null;

          final expected = _totalBytes[videoId];
          _recordDiagnostic('[PulseDownload][$videoId] sequential bytes=$offset expected=$expected');
          if (expected != null && offset != expected) {
            throw HttpException(
              'Incomplete audio response: received $offset of $expected bytes.',
            );
          }
          notifyListeners();
          break;
        } catch (error, stack) {
          _recordDiagnostic('[PulseDownload][$videoId] sequential attempt ${attempt + 1} failed at byte=$offset: $error\n$stack');
          await sink?.close();
          attempt++;
          if (attempt >= 3) rethrow;
          // Resume from the durable partial file after refreshing the URL.
          final durableOffset = await partialFile.length();
          offset = durableOffset;
          _receivedBytes[videoId] = offset;
          response = await youtube.openAudioStream(
            videoId,
            offset > 0 ? offset : null,
            null,
          );
          if (offset > 0 && response.offset != offset) {
            await response.stream.drain<void>();
            await partialFile.delete();
            offset = 0;
            _receivedBytes[videoId] = 0;
            response = await youtube.openAudioStream(videoId, null, null);
          }
          _totalBytes[videoId] =
              response.sourceLength ??
              (offset == 0 ? response.contentLength : _totalBytes[videoId]);
        }
      }

      final actualLength = await partialFile.length();
      final expectedLength = _totalBytes[videoId];
      if (actualLength == 0 ||
          (expectedLength != null && actualLength != expectedLength)) {
        throw HttpException(
          'Downloaded audio failed length verification '
          '(received $actualLength, expected $expectedLength).',
        );
      }

      // Publish the final path only after the audio file is fully verified.
      if (await audioFile.exists()) await audioFile.delete();
      await partialFile.rename(audioFile.path);
      partialFile = null;

      }

      // Resolve the final file after the verified partial has been renamed.
      final completedAudioFile = audioFile!;
      // Resolve and save the exact YouTube thumbnail before publishing. For
      // M4A, also write the cover and text tags into the audio container itself.
      _recordDiagnostic('[PulseDownload][$videoId] audio verified bytes=${await completedAudioFile.length()}');
      final artwork = await artworkFuture;
      _recordDiagnostic('[PulseDownload][$videoId] artwork=${artwork == null ? "not found" : "${artwork.bytes.length} bytes (${artwork.extension})"}');
      if (artwork != null) {
        artworkPath = await _saveArtwork(
          videoId,
          artwork.bytes,
          artwork.extension,
        );
      }
      final parsedTitle = YoutubeTitleParser.parse(track.title);
      final parsedArtist = parsedTitle.artist;
      final resolvedArtist = _isUsableArtist(parsedArtist)
          ? parsedArtist!
          : artwork?.artist?.trim().isNotEmpty == true
              ? artwork!.artist!.trim()
              : _cleanUploaderArtist(track.artist) ?? '';
      if (completedAudioFile.path.toLowerCase().endsWith('.m4a')) {
        try {
          final sourceBytes = await completedAudioFile.readAsBytes();
          _recordDiagnostic('[PulseDownload][$videoId] tagging M4A inputBytes=${sourceBytes.length} artworkBytes=${artwork?.bytes.length ?? 0} title="${parsedTitle.title}" artist="$resolvedArtist"');
          final taggedBytes = Mp4Tagger.embedMetadata(
            sourceBytes,
            artwork: artwork?.bytes,
            title: parsedTitle.title,
            artist: resolvedArtist,
            onDiagnostic: (message) => _recordDiagnostic(
              '[PulseDownload][$videoId] $message',
            ),
          );
          if (taggedBytes != null) {
            await completedAudioFile.writeAsBytes(taggedBytes, flush: true);
            _recordDiagnostic('[PulseDownload][$videoId] M4A tagging success outputBytes=${taggedBytes.length}');
          } else {
            _recordDiagnostic('[PulseDownload][$videoId] M4A tagger returned null; no tags embedded');
          }
        } catch (error, stack) {
          _recordDiagnostic('[PulseDownload][$videoId] M4A tagging exception: $error\n$stack');
        }
      } else {
        _recordDiagnostic('Pulse download: artwork retained as sidecar for WebM track $videoId; WebM attachment embedding is not supported by this tagger.');
      }

      // Publish only after metadata embedding, so MediaStore receives the
      // tagged audio file rather than the untagged source.
      if (Platform.isAndroid) {
        final mimeType = completedAudioFile.path.toLowerCase().endsWith('.webm')
            ? 'audio/webm'
            : 'audio/mp4';
        _recordDiagnostic('[PulseDownload][$videoId] MediaStore publish started mimeType=$mimeType');
        final publishedUri = await const MethodChannel('com.pulse/media').invokeMethod<String>(
          'publishAudio',
          {
            'sourcePath': completedAudioFile.path,
            'title': parsedTitle.title,
            'artist': resolvedArtist,
            'videoId': videoId,
            'mimeType': mimeType,
          },
        );
        _recordDiagnostic('[PulseDownload][$videoId] MediaStore publish result=${publishedUri ?? "no URI returned"}');
      }

      _entries[videoId] = _DownloadEntry(
        title: parsedTitle.title,
        artist: resolvedArtist,
        durationMs: track.durationMs,
        path: audioFile.path,
        artworkPath: artworkPath,
        artworkUri: artworkPath != null ? 'file://$artworkPath' : track.artworkUri,
        downloadedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await _persist();
      _recordDiagnostic('[PulseDownload][$videoId] COMPLETE elapsedMs=${DateTime.now().difference(downloadStartedAt).inMilliseconds} bytes=${await completedAudioFile.length()} artist="$resolvedArtist" artworkSidecar=${artworkPath != null}');
      _progress[videoId] = 1;
      notifyListeners();
    } catch (error, stack) {
      _recordDiagnostic('[PulseDownload][$videoId] FAILED elapsedMs=${DateTime.now().difference(downloadStartedAt).inMilliseconds}: $error\n$stack');
      // Preserve partial audio for the next attempt. Never delete good bytes
      // just because a connection dropped or optional metadata failed.
      if (audioFile != null &&
          await audioFile.exists() &&
          !_entries.containsKey(videoId)) {
        await audioFile.delete();
      }
      if (artworkPath != null) {
        final artwork = File(artworkPath);
        if (await artwork.exists()) await artwork.delete();
      }
      rethrow;
    } finally {
      _downloading.remove(videoId);
      _activeTracks.remove(videoId);
      _progress.remove(videoId);
      _receivedBytes.remove(videoId);
      _totalBytes.remove(videoId);
      notifyListeners();
    }
  }

  Future<String?> _downloadInChunks({
    required String videoId,
    required File partialFile,
    required int resumeOffset,
    required void Function(double)? onProgress,
  }) async {
    const chunkSize = 2 * 1024 * 1024;
    const concurrency = 3;
    // A legacy partial file is a contiguous prefix. Keep resuming it with the
    // sequential path; a parallel sparse file cannot safely use file.length
    // as its resume offset after interruption.
    if (resumeOffset > 0) return null;

    StreamAudioResponse probe;
    try {
      _recordDiagnostic('[PulseDownload][$videoId] chunk capability probe range=$resumeOffset-$resumeOffset');
      probe = await youtube.openDownloadRange(videoId, resumeOffset, resumeOffset);
    } on UnsupportedError catch (error) {
      _recordDiagnostic('[PulseDownload][$videoId] range requests unsupported: $error');
      return null;
    }
    final total = probe.sourceLength;
    final extension = probe.contentType.toLowerCase().contains('mp4')
        ? 'm4a'
        : 'webm';
    await probe.stream.drain<void>();
    if (total == null || total <= resumeOffset) return null;
    if ((partialFile.path.endsWith('.m4a.part') && extension != 'm4a') ||
        (partialFile.path.endsWith('.webm.part') && extension != 'webm')) {
      return null;
    }
    _totalBytes[videoId] = total;
    _recordDiagnostic('[PulseDownload][$videoId] chunk transfer format=$extension totalBytes=$total chunkSize=$chunkSize concurrency=$concurrency');

    // Create the sparse destination exactly once. Opening it with writeOnly
    // inside each worker truncates the whole file, destroying other chunks.
    final destination = await partialFile.open(mode: FileMode.writeOnly);
    await destination.truncate(total);
    await destination.close();

    final ranges = <(int, int)>[];
    for (var start = resumeOffset; start < total; start += chunkSize) {
      ranges.add((start, (start + chunkSize - 1).clamp(0, total - 1)));
    }
    var nextRange = 0;
    var completedBytes = resumeOffset;
    final chunkFiles = List<File>.generate(
      ranges.length,
      (index) => File('${partialFile.path}.$index.chunk'),
    );

    Future<void> worker() async {
      while (true) {
        final rangeIndex = nextRange++;
        if (rangeIndex >= ranges.length) return;
        final (start, end) = ranges[rangeIndex];
        final expected = end - start + 1;
        final chunkFile = chunkFiles[rangeIndex];
        var succeeded = false;
        Object? lastError;
        for (var attempt = 0; attempt < 3 && !succeeded; attempt++) {
          IOSink? sink;
          try {
            final response = await youtube.openDownloadRange(videoId, start, end);
            if (response.offset != start || response.contentLength != expected) {
              await response.stream.drain<void>();
              throw HttpException('Invalid chunk length for bytes $start-$end.');
            }
            sink = chunkFile.openWrite(mode: FileMode.write);
            var received = 0;
            await for (final data in response.stream) {
              received += data.length;
              if (received > expected) {
                throw HttpException('Chunk exceeded requested byte range.');
              }
              sink.add(data);
            }
            await sink.flush();
            await sink.close();
            sink = null;
            if (received != expected || await chunkFile.length() != expected) {
              throw HttpException('Incomplete chunk: received $received of $expected bytes.');
            }
            succeeded = true;
            _recordDiagnostic('[PulseDownload][$videoId] chunk ${rangeIndex + 1}/${ranges.length} range=$start-$end bytes=$received');
            completedBytes += received;
            _receivedBytes[videoId] = completedBytes;
            _progress[videoId] = (completedBytes / total).clamp(0.0, 1.0);
            onProgress?.call(_progress[videoId]!);
            notifyListeners();
          } catch (error, stack) {
            lastError = error;
            await sink?.close();
            _recordDiagnostic('[PulseDownload][$videoId] chunk ${rangeIndex + 1}/${ranges.length} range=$start-$end attempt=${attempt + 1}/3 failed: $error\n$stack');
            if (attempt < 2) {
              await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
            }
          }
        }
        if (!succeeded) {
          throw HttpException('Could not download bytes $start-$end: $lastError');
        }
      }
    }

    try {
      await Future.wait(List.generate(
        concurrency < ranges.length ? concurrency : ranges.length,
        (_) => worker(),
      ));
      // Merge independently downloaded chunks in byte-range order. Each
      // worker owns a separate file, so parallel writes cannot truncate or
      // overwrite another worker's data.
      final sink = partialFile.openWrite(mode: FileMode.write);
      try {
        for (var index = 0; index < chunkFiles.length; index++) {
          final chunkFile = chunkFiles[index];
          final expected = ranges[index].$2 - ranges[index].$1 + 1;
          if (!await chunkFile.exists() || await chunkFile.length() != expected) {
            throw HttpException('Chunk $index failed final size verification.');
          }
          await for (final data in chunkFile.openRead()) {
            sink.add(data);
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (await partialFile.length() != total) {
        throw HttpException('Chunked download size verification failed.');
      }
      for (final chunkFile in chunkFiles) {
        if (await chunkFile.exists()) await chunkFile.delete();
      }
    } catch (_) {
      // Never retain a partially merged file as a resumable prefix.
      if (await partialFile.exists()) await partialFile.delete();
      for (final chunkFile in chunkFiles) {
        if (await chunkFile.exists()) await chunkFile.delete();
      }
      rethrow;
    }
    _receivedBytes[videoId] = total;
    _progress[videoId] = 1;
    return extension;
  }

  /// Deletes the downloaded file(s) and index entry for [videoId].
  Future<void> remove(String videoId) async {
    final entry = _entries.remove(videoId);
    if (entry == null) return;
    for (final path in [entry.path, entry.artworkPath]) {
      if (path == null) continue;
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
    await _persist();
    notifyListeners();
  }

  Future<Directory> _downloadsDirectory() async {    final cached = _directory;
    if (cached != null) return cached;
    final root = await getApplicationDocumentsDirectory();
    final directory = Directory('${root.path}/downloads');
    if (!await directory.exists()) await directory.create(recursive: true);
    return _directory = directory;
  }

  String _normalizeTrackText(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'\[[^\]]*\]|\([^)]*\)'), ' ')
      .replaceAll(RegExp(r'\b(official|video|audio|lyrics|lyric|visualizer|visualiser|hd|4k|remastered|remaster|explicit|clean)\b'), ' ')
      .replaceAll(RegExp(r'\b(feat|featuring|ft)\.?\b'), ' ')
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');

  bool _isUsableArtist(String? value) {
    final artist = value?.trim().toLowerCase() ?? '';
    return artist.isNotEmpty &&
        !const {'unknown', 'unknown artist', 'youtube', 'youtube music',
          'various artists', 'n/a', 'null', 'topic'}.contains(artist);
  }

  String? _cleanUploaderArtist(String value) {
    var artist = value.trim();
    if (artist.toLowerCase().endsWith(' - topic')) {
      artist = artist.substring(0, artist.length - 8).trim();
    }
    return _isUsableArtist(artist) ? artist : null;
  }

  Future<({Uint8List bytes, String extension, String? artist})?> _downloadArtwork(
    Track track,
  ) async {
    final candidates = <({String url, String? artist})>[];
    final parsed = YoutubeTitleParser.parse(track.title);
    final cleanedTitle = _normalizeTrackText(parsed.title);
    final titleArtist = _cleanUploaderArtist(parsed.artist ?? '');
    final knownArtist = titleArtist ?? _cleanUploaderArtist(track.artist);

    try {
      final term = [cleanedTitle, if (knownArtist != null) knownArtist].join(' ');
      final lookup = Uri.https('itunes.apple.com', '/search', {
        'term': term,
        'entity': 'song',
        'limit': '50',
      });
      final request = await _http.getUrl(lookup);
      final response = await request.close();
      if (response.statusCode == HttpStatus.ok) {
        final builder = BytesBuilder(copy: false);
        await for (final chunk in response) {
          builder.add(chunk);
          if (builder.length > 1024 * 1024) break;
        }
        final decoded = jsonDecode(utf8.decode(builder.takeBytes()));
        if (decoded is Map<String, dynamic> && decoded['results'] is List) {
          final wantedWords = cleanedTitle.split(' ').where((word) => word.length > 1).toSet();
          Map<String, dynamic>? best;
          var bestScore = 0.0;
          for (final item in (decoded['results'] as List).whereType<Map<String, dynamic>>()) {
            final name = _normalizeTrackText(item['trackName']?.toString() ?? '');
            if (name.isEmpty || wantedWords.isEmpty) continue;
            final candidateWords = name.split(' ').where((word) => word.length > 1).toSet();
            if (candidateWords.isEmpty) continue;
            final overlap = wantedWords.intersection(candidateWords).length;
            final precision = overlap / wantedWords.length;
            final recall = overlap / candidateWords.length;
            var score = (precision + recall) == 0 ? 0.0 : 2 * precision * recall / (precision + recall);
            if (name == cleanedTitle) {
              score = 1.0;
            } else if (name.contains(cleanedTitle) || cleanedTitle.contains(name)) {
              score = score < 0.88 ? 0.88 : score;
            }
            final candidateArtist = item['artistName']?.toString();
            if (knownArtist != null && _isUsableArtist(candidateArtist)) {
              final a = _normalizeTrackText(knownArtist);
              final b = _normalizeTrackText(candidateArtist!);
              if (a == b || a.contains(b) || b.contains(a)) score += 0.08;
            }
            if (score > bestScore) {
              bestScore = score;
              best = item;
            }
          }
          if (best != null && bestScore >= 0.58) {
            final image = best['artworkUrl100']?.toString();
            if (image != null && image.isNotEmpty) {
              final artist = best['artistName']?.toString();
              candidates.add((
                url: image.replaceFirst('100x100bb', '600x600bb'),
                artist: _isUsableArtist(artist) ? artist : null,
              ));
            }
          }
        }
      } else {
        await response.drain<void>();
      }
    } catch (error) {
      _recordDiagnostic('Pulse artwork catalogue lookup failed: $error');
    }

    final uri = track.artworkUri;
    if (uri != null &&
        (uri.startsWith('http://') || uri.startsWith('https://')) &&
        !candidates.any((item) => item.url == uri)) {
      candidates.add((url: uri, artist: knownArtist));
    }
    final videoId = track.videoId;
    if (videoId != null && videoId.isNotEmpty) {
      for (final quality in ['maxresdefault', 'hqdefault', 'mqdefault']) {
        final fallback = 'https://i.ytimg.com/vi/$videoId/$quality.jpg';
        if (!candidates.any((item) => item.url == fallback)) {
          candidates.add((url: fallback, artist: knownArtist));
        }
      }
    }
    _recordDiagnostic('[PulseDownload][${track.videoId}] artwork candidates=${candidates.length} title="${parsed.title}" artist="${knownArtist ?? "unresolved"}"');
    for (final candidate in candidates) {
      try {
        final request = await _http.getUrl(Uri.parse(candidate.url));
        final response = await request.close();
        if (response.statusCode != HttpStatus.ok) {
          _recordDiagnostic('[PulseDownload][${track.videoId}] artwork HTTP ${response.statusCode} host=${Uri.tryParse(candidate.url)?.host}');
          await response.drain<void>();
          continue;
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in response) {
          builder.add(chunk);
          if (builder.length > 8 * 1024 * 1024) break;
        }
        final bytes = builder.takeBytes();
        final png = bytes.length > 8 && bytes[0] == 0x89 &&
            bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47;
        final jpeg = bytes.length > 3 && bytes[0] == 0xFF &&
            bytes[1] == 0xD8 && bytes[2] == 0xFF;
        final webp = bytes.length > 12 &&
            String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
            String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP';
        if (png || jpeg || webp) {
          _recordDiagnostic('[PulseDownload][${track.videoId}] artwork success bytes=${bytes.length} type=${png ? "png" : webp ? "webp" : "jpg"} host=${Uri.tryParse(candidate.url)?.host}');
          return (
            bytes: bytes,
            extension: png ? 'png' : webp ? 'webp' : 'jpg',
            artist: candidate.artist,
          );
        }
      } catch (error, stack) {
        _recordDiagnostic('[PulseDownload][${track.videoId}] artwork source failed host=${Uri.tryParse(candidate.url)?.host}: $error\n$stack');
        // Try the next artwork source.
      }
    }
    _recordDiagnostic('[PulseDownload][${track.videoId}] artwork lookup exhausted all candidates');
    return null;
  }

  Future<String?> _saveArtwork(
    String videoId,
    Uint8List bytes,
    String extension,
  ) async {
    try {
      final directory = await _downloadsDirectory();
      final file = File('${directory.path}/art_$videoId.$extension');
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  Future<void> _persist() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        _prefsKey,
        jsonEncode({
          for (final entry in _entries.entries) entry.key: entry.value.toJson(),
        }),
      );
    } catch (_) {
      // Persistence is best-effort; the in-memory index still works.
    }
  }

  void disposeStore() {
    _http.close(force: true);
    dispose();
  }
}