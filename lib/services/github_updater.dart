import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

class UpdateRelease {
  const UpdateRelease({
    required this.version,
    required this.buildNumber,
    required this.downloadUrl,
    required this.fileSize,
    required this.releaseNotes,
  });

  final String version;
  final int buildNumber;
  final String downloadUrl;
  final int fileSize;
  final String releaseNotes;
}

class GitHubUpdater {
  static const _releaseApi =
      'https://api.github.com/repos/jumagee7/Pulse/releases/latest';
  static const _userAgent = 'Pulse-Android-Updater';

  final HttpClient _client = HttpClient()..connectionTimeout = const Duration(seconds: 20);

  Future<UpdateRelease?> checkForUpdate() async {
    final packageInfo = await PackageInfo.fromPlatform();
    final currentBuild = int.tryParse(packageInfo.buildNumber) ?? 1;
    final request = await _client.getUrl(Uri.parse(_releaseApi));
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
      ..set(HttpHeaders.userAgentHeader, _userAgent);
    final response = await request.close().timeout(const Duration(seconds: 25));
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode == HttpStatus.notFound) {
      throw HttpException('No official GitHub release has been published yet.');
    }
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('GitHub returned HTTP ${response.statusCode}.');
    }

    final release = jsonDecode(body) as Map<String, dynamic>;
    if (release['draft'] == true || release['prerelease'] == true) return null;
    final tag = release['tag_name'] as String? ?? '';
    final buildMatch = RegExp(r'-build(\d+)$').firstMatch(tag);
    if (buildMatch == null) {
      throw const FormatException('The latest GitHub release has no build number in its tag.');
    }
    final latestBuild = int.parse(buildMatch.group(1)!);
    if (latestBuild <= currentBuild) return null;

    final assets = (release['assets'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>();
    Map<String, dynamic>? apk;
    for (final asset in assets) {
      if (asset['name'] == 'pulse-universal.apk') {
        apk = asset;
        break;
      }
    }
    if (apk == null) {
      throw const FormatException('The latest release does not contain pulse-universal.apk.');
    }
    final downloadUrl = apk['browser_download_url'] as String?;
    if (downloadUrl == null || !downloadUrl.startsWith('https://')) {
      throw const FormatException('The latest release APK URL is invalid.');
    }
    return UpdateRelease(
      version: release['name'] as String? ?? tag,
      buildNumber: latestBuild,
      downloadUrl: downloadUrl,
      fileSize: (apk['size'] as num?)?.toInt() ?? 0,
      releaseNotes: release['body'] as String? ?? '',
    );
  }

  Future<File?> cachedApkFor(UpdateRelease release) async {
    final file = await _apkFile(release.buildNumber);
    return await file.exists() && await file.length() > 0 ? file : null;
  }

  Future<File> download(
    UpdateRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {
    final request = await _client.getUrl(Uri.parse(release.downloadUrl));
    request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
    request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('APK download returned HTTP ${response.statusCode}.');
    }
    final total = response.contentLength > 0 ? response.contentLength : release.fileSize;
    final file = await _apkFile(release.buildNumber);
    await file.parent.create(recursive: true);
    if (await file.exists()) await file.delete();
    final sink = file.openWrite();
    var received = 0;
    try {
      await for (final chunk in response) {
        sink.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }
      await sink.flush();
      await sink.close();
    } catch (_) {
      await sink.close();
      if (await file.exists()) await file.delete();
      rethrow;
    }
    if (received == 0 || (total > 0 && received != total)) {
      if (await file.exists()) await file.delete();
      throw const FileSystemException('Downloaded APK is incomplete.');
    }
    onProgress(received, total);
    return file;
  }

  Future<File> _apkFile(int buildNumber) async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}/updates/pulse-update-build-$buildNumber.apk');
  }

  void close() => _client.close(force: true);
}
).firstMatch(tag);
    if (buildMatch == null) {
      throw const FormatException('The latest GitHub release has no build number in its tag.');
    }
    final latestBuild = int.parse(buildMatch.group(1)!);
    if (latestBuild <= currentBuild) return null;

    final assets = (release['assets'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>();
    Map<String, dynamic>? apk;
    for (final asset in assets) {
      if (asset['name'] == 'pulse-universal.apk') {
        apk = asset;
        break;
      }
    }
    if (apk == null) {
      throw const FormatException('The latest release does not contain pulse-universal.apk.');
    }
    final downloadUrl = apk['browser_download_url'] as String?;
    if (downloadUrl == null || !downloadUrl.startsWith('https://')) {
      throw const FormatException('The latest release APK URL is invalid.');
    }
    return UpdateRelease(
      version: release['name'] as String? ?? tag,
      buildNumber: latestBuild,
      downloadUrl: downloadUrl,
      fileSize: (apk['size'] as num?)?.toInt() ?? 0,
      releaseNotes: release['body'] as String? ?? '',
    );
  }

  Future<File?> cachedApkFor(UpdateRelease release) async {
    final file = await _apkFile(release.buildNumber);
    return await file.exists() && await file.length() > 0 ? file : null;
  }

  Future<File> download(
    UpdateRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {
    final request = await _client.getUrl(Uri.parse(release.downloadUrl));
    request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
    request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('APK download returned HTTP ${response.statusCode}.');
    }
    final total = response.contentLength > 0 ? response.contentLength : release.fileSize;
    final file = await _apkFile(release.buildNumber);
    await file.parent.create(recursive: true);
    if (await file.exists()) await file.delete();
    final sink = file.openWrite();
    var received = 0;
    try {
      await for (final chunk in response) {
        sink.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }
      await sink.flush();
      await sink.close();
    } catch (_) {
      await sink.close();
      if (await file.exists()) await file.delete();
      rethrow;
    }
    if (received == 0 || (total > 0 && received != total)) {
      if (await file.exists()) await file.delete();
      throw const FileSystemException('Downloaded APK is incomplete.');
    }
    onProgress(received, total);
    return file;
  }

  Future<File> _apkFile(int buildNumber) async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}/updates/pulse-update-build-$buildNumber.apk');
  }

  void close() => _client.close(force: true);
}
