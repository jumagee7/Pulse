// ignore_for_file: avoid_print
import 'dart:convert';
import 'package:http/http.dart' as http;

Future<void> main() async {
  var response = await http.get(
    Uri.parse('https://www.youtube.com/sw.js_data'),
    headers: const {
      'User-Agent': 'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip',
      'Content-Type': 'application/json',
    },
  );
  print('status=${response.statusCode} len=${response.body.length}');
  var body = response.body;
  if (body.startsWith(")]}'")) body = body.substring(4);
  try {
    final data = jsonDecode(body);
    final value = data[0][2][0][0][13];
    print('visitorData=${value is String ? value.substring(0, value.length > 20 ? 20 : value.length) : value}');
  } catch (e) {
    print('parse failed: $e');
    print(body.substring(0, body.length > 300 ? 300 : body.length));
  }
}
