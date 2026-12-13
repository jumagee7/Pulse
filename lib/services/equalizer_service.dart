import 'package:flutter/services.dart';

class PulseEqualizer {
  static const _channel = MethodChannel('com.pulse/equalizer');

  Future<PulseEqualizerParameters> getParameters(int audioSessionId) async {
    final response = await _channel.invokeMapMethod<String, Object?>(
      'getParameters',
      {'audioSessionId': audioSessionId},
    );
    if (response == null ||
        response['enabled'] is! bool ||
        response['minDecibels'] is! num ||
        response['maxDecibels'] is! num ||
        response['bands'] is! List<Object?>) {
      throw const FormatException('Android returned invalid equalizer data.');
    }

    final bands = (response['bands'] as List<Object?>)
        .map(_parseBand)
        .toList(growable: false);
    return PulseEqualizerParameters(
      enabled: response['enabled'] as bool,
      minDecibels: (response['minDecibels'] as num).toDouble(),
      maxDecibels: (response['maxDecibels'] as num).toDouble(),
      bands: bands,
    );
  }

  Future<void> setEnabled(int audioSessionId, bool enabled) =>
      _channel.invokeMethod<void>('setEnabled', {
        'audioSessionId': audioSessionId,
        'enabled': enabled,
      });

  Future<void> setBandGain({
    required int audioSessionId,
    required int bandIndex,
    required double gain,
  }) => _channel.invokeMethod<void>('setBandGain', {
    'audioSessionId': audioSessionId,
    'bandIndex': bandIndex,
    'gain': gain,
  });

  PulseEqualizerBand _parseBand(Object? value) {
    if (value is! Map<Object?, Object?> ||
        value['index'] is! int ||
        value['lowerFrequency'] is! num ||
        value['upperFrequency'] is! num ||
        value['centerFrequency'] is! num ||
        value['gain'] is! num) {
      throw const FormatException('Android returned an invalid EQ band.');
    }
    return PulseEqualizerBand(
      index: value['index'] as int,
      lowerFrequency: (value['lowerFrequency'] as num).toDouble(),
      upperFrequency: (value['upperFrequency'] as num).toDouble(),
      centerFrequency: (value['centerFrequency'] as num).toDouble(),
      gain: (value['gain'] as num).toDouble(),
    );
  }
}

class PulseEqualizerParameters {
  const PulseEqualizerParameters({
    required this.enabled,
    required this.minDecibels,
    required this.maxDecibels,
    required this.bands,
  });

  final bool enabled;
  final double minDecibels;
  final double maxDecibels;
  final List<PulseEqualizerBand> bands;
}

class PulseEqualizerBand {
  const PulseEqualizerBand({
    required this.index,
    required this.lowerFrequency,
    required this.upperFrequency,
    required this.centerFrequency,
    required this.gain,
  });

  final int index;
  final double lowerFrequency;
  final double upperFrequency;
  final double centerFrequency;
  final double gain;
}
