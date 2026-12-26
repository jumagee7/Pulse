import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';

import 'app.dart';
import 'services/music_handler.dart';
import 'services/cast_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final handler = await AudioService.init(
    builder: PulseAudioHandler.new,
    config: AudioServiceConfig(
      androidNotificationChannelId: 'com.pulse.music.playback',
      androidNotificationChannelName: 'Pulse playback',
      androidNotificationChannelDescription: 'Playback controls for Pulse',
      androidStopForegroundOnPause: true,
      androidNotificationOngoing: true,
      androidNotificationIcon: 'drawable/ic_stat_pulse',
      androidBrowsableRootExtras: const {
        AndroidContentStyle.supportedKey: true,
        AndroidContentStyle.browsableHintKey:
            AndroidContentStyle.categoryListItemHintValue,
        AndroidContentStyle.playableHintKey:
            AndroidContentStyle.listItemHintValue,
      },
    ),
  );
  await PulseCastService.instance.initialize();
  runApp(PulseApp(handler: handler));
}
