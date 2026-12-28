import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';

import '../services/cast_service.dart';
import '../services/music_handler.dart';
import 'pulse_widgets.dart';

/// Phone-as-remote panel shown while connected to a Cast device.
class CastRemote extends StatefulWidget {
  const CastRemote({super.key, required this.handler});
  final PulseAudioHandler handler;

  @override
  State<CastRemote> createState() => _CastRemoteState();
}

class _CastRemoteState extends State<CastRemote> {
  double? _volume;

  String _time(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final cast = PulseCastService.instance;
    final handler = widget.handler;
    return StreamBuilder<PlaybackState>(
      stream: handler.playbackState,
      builder: (context, snapshot) {
        final playing = snapshot.data?.playing ?? false;
        final item = handler.mediaItem.value;
        final position = cast.position;
        final duration = item?.duration ?? Duration.zero;
        Widget button(IconData icon, String tip, VoidCallback onPressed) =>
            IconButton(
              tooltip: tip,
              onPressed: onPressed,
              icon: Icon(icon, color: pulseText),
            );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              item?.title ?? 'Nothing playing',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: pulseText),
            ),
            const SizedBox(height: 8),
            PulseSeekBar(
              duration: duration,
              position: position,
              onSeek: (value) => cast.seek(value, handler),
            ),
            Text(
              '${_time(position)} / ${_time(duration)}',
              style: const TextStyle(color: pulseMuted, fontSize: 11),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                button(Icons.skip_previous_rounded, 'Previous on TV',
                    () => cast.skipPrevious(handler)),
                button(Icons.replay_10_rounded, 'Back 10 seconds',
                    () => cast.seekBy(const Duration(seconds: -10), handler)),
                button(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  'Play or pause on TV',
                  () => cast.togglePlayback(handler),
                ),
                button(Icons.forward_10_rounded, 'Forward 10 seconds',
                    () => cast.seekBy(const Duration(seconds: 10), handler)),
                button(Icons.skip_next_rounded, 'Next on TV',
                    () => cast.skipNext(handler)),
              ],
            ),
            Row(
              children: [
                const Icon(Icons.volume_up_rounded, color: pulseMuted),
                Expanded(
                  child: Slider(
                    value: (_volume ?? cast.volume).clamp(0.0, 1.0),
                    activeColor: pulseRed,
                    onChanged: (value) => setState(() => _volume = value),
                    onChangeEnd: (value) {
                      cast.setVolume(value);
                      setState(() => _volume = value);
                    },
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
