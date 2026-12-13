// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

const clients = <String, Map<String, Object?>>{
  'ANDROID_VR': {'clientName': 'ANDROID_VR', 'clientVersion': '1.65.10', 'deviceMake': 'Oculus', 'deviceModel': 'Quest 3', 'osName': 'Android', 'osVersion': '12L'},
  'IOS': {'clientName': 'IOS', 'clientVersion': '20.10.4', 'deviceMake': 'Apple', 'deviceModel': 'iPhone16,2', 'osName': 'iPhone', 'osVersion': '18.3.2.22D82'},
  'MWEB': {'clientName': 'MWEB', 'clientVersion': '2.20251210.01.00'},
  'WEB_EMBEDDED': {'clientName': 'WEB_EMBEDDED_PLAYER', 'clientVersion': '1.20251211.01.00', 'clientScreen': 'EMBED'},
  'TVHTML5_SIMPLY': {'clientName': 'TVHTML5_SIMPLY_EMBEDDED_PLAYER', 'clientVersion': '2.0'},
};

Future<void> main() async {
  const id = 'jNQXAC9IVRw';
  final client = HttpClient()..autoUncompress = true;
  for (final entry in clients.entries) {
    try {
      final body = json.encode({
        'context': {'client': entry.value},
        'videoId': id,
      });
      final req = await client.postUrl(
        Uri.parse('https://www.youtube.com/youtubei/v1/player?key=AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8'),
      );
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      req.headers.set(HttpHeaders.userAgentHeader, 'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip');
      req.write(body);
      final res = await req.close();
      final text = await res.transform(utf8.decoder).join();
      final data = json.decode(text);
      final status = data['playabilityStatus']?['status'];
      final reason = data['playabilityStatus']?['reason'];
      final formats = (data['streamingData']?['adaptiveFormats'] as List? ?? []);
      final audio = formats.where((f) => (f['mimeType'] as String? ?? '').startsWith('audio/')).toList();
      final withUrl = audio.where((f) => f['url'] != null).length;
      print('${entry.key}: $status ${reason ?? ''} audio=${audio.length} withUrl=$withUrl bytes=${text.length}');
    } catch (e) {
      print('${entry.key}: ERROR $e');
    }
  }
  client.close(force: true);
}
