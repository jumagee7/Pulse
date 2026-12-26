import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/equalizer_service.dart';
import '../services/library_store.dart';
import '../services/music_handler.dart';
import '../widgets/pulse_widgets.dart';

class EqualizerSheet extends StatefulWidget {
  const EqualizerSheet({super.key, required this.handler, required this.store});

  final PulseAudioHandler handler;
  final LibraryStore store;

  @override
  State<EqualizerSheet> createState() => _EqualizerSheetState();
}

class _EqualizerSheetState extends State<EqualizerSheet> {
  final _equalizer = PulseEqualizer();
  PulseEqualizerParameters? _parameters;
  int? _audioSessionId;
  final Map<int, double> _gains = {};
  String? _selectedPreset;
  String? _error;
  bool _enabled = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadParameters();
  }

  Future<void> _loadParameters() async {
    if (!widget.handler.equalizerSupported) {
      setState(() {
        _loading = false;
        _error = 'The equalizer is available on Android only.';
      });
      return;
    }
    final audioSessionId = widget.handler.player.androidAudioSessionId;
    if (widget.handler.player.currentIndex == null ||
        audioSessionId == null ||
        audioSessionId <= 0) {
      setState(() {
        _loading = false;
        _error = 'Start playback once to initialize the equalizer bands.';
      });
      return;
    }
    try {
      final savedSettings = await widget.store.loadEqualizerSettings();
      final parameters = await _equalizer.getParameters(audioSessionId);
      if (!mounted) return;
      if (parameters.bands.isEmpty) {
        setState(() {
          _loading = false;
          _error = 'No equalizer bands are available on this device.';
        });
        return;
      }
      final gains = <int, double>{};
      for (final band in parameters.bands) {
        final savedGain = savedSettings.gains[_bandKey(band.centerFrequency)];
        final gain = savedGain == null
            ? band.gain
            : savedGain
                  .clamp(parameters.minDecibels, parameters.maxDecibels)
                  .toDouble();
        if (savedGain != null) {
          await _equalizer.setBandGain(
            audioSessionId: audioSessionId,
            bandIndex: band.index,
            gain: gain,
          );
        }
        gains[band.index] = gain;
      }
      final enabled = savedSettings.enabled ?? parameters.enabled;
      await _equalizer.setEnabled(audioSessionId, enabled);
      if (!mounted) return;
      setState(() {
        _audioSessionId = audioSessionId;
        _parameters = parameters;
        _gains.addAll(gains);
        _enabled = enabled;
        _selectedPreset = savedSettings.preset;
        _loading = false;
        _error = null;
      });
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message ?? 'The equalizer could not be opened.';
      });
    }
  }

  Future<void> _setEnabled(bool enabled) async {
    try {
      final audioSessionId = _audioSessionId;
      if (audioSessionId == null) {
        setState(() => _error = 'Playback is no longer available.');
        return;
      }
      await _equalizer.setEnabled(audioSessionId, enabled);
      if (mounted) setState(() => _enabled = enabled);
      await _persistSettings(enabled: enabled);
    } on PlatformException catch (error) {
      if (mounted) {
        setState(
          () => _error = error.message ?? 'The equalizer could not be changed.',
        );
      }
    }
  }

  Future<void> _setGain(PulseEqualizerBand band, double gain) async {
    try {
      final audioSessionId = _audioSessionId;
      if (audioSessionId == null) {
        setState(() => _error = 'Playback is no longer available.');
        return;
      }
      await _equalizer.setBandGain(
        audioSessionId: audioSessionId,
        bandIndex: band.index,
        gain: gain,
      );
      if (mounted) {
        setState(() {
          _gains[band.index] = gain;
          _selectedPreset = null;
          _error = null;
        });
        await _persistSettings(gains: _currentGains(), clearPreset: true);
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(
          () =>
              _error = error.message ?? 'The equalizer band could not be set.',
        );
      }
    }
  }

  Future<void> _resetBands() async {
    await _applyPreset(_equalizerPresets.first);
  }

  Future<void> _applyPreset(_EqualizerPreset preset) async {
    final parameters = _parameters;
    if (parameters == null) return;

    final appliedGains = <int, double>{};
    try {
      for (final band in parameters.bands) {
        final gain = preset
            .gainAt(band.centerFrequency)
            .clamp(parameters.minDecibels, parameters.maxDecibels)
            .toDouble();
        final audioSessionId = _audioSessionId;
        if (audioSessionId == null) {
          throw PlatformException(
            code: 'AUDIO_SESSION_UNAVAILABLE',
            message: 'Playback is no longer available.',
          );
        }
        await _equalizer.setBandGain(
          audioSessionId: audioSessionId,
          bandIndex: band.index,
          gain: gain,
        );
        appliedGains[band.index] = gain;
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _gains.addAll(appliedGains);
          _selectedPreset = null;
          _error = error.message ?? 'The equalizer preset could not be set.';
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _gains.addAll(appliedGains);
      _selectedPreset = preset.name;
      _error = null;
    });
    await _persistSettings(
      preset: preset.name,
      gains: {
        for (final band in parameters.bands)
          _bandKey(band.centerFrequency): appliedGains[band.index]!,
      },
    );
  }

  Map<String, double> _currentGains() {
    final parameters = _parameters;
    if (parameters == null) return const {};
    return {
      for (final band in parameters.bands)
        _bandKey(band.centerFrequency): _gains[band.index] ?? band.gain,
    };
  }

  Future<void> _persistSettings({
    bool? enabled,
    String? preset,
    bool clearPreset = false,
    Map<String, double>? gains,
  }) async {
    try {
      await widget.store.saveEqualizerSettings(
        enabled: enabled,
        preset: preset,
        clearPreset: clearPreset,
        gains: gains,
      );
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message ?? 'Could not save equalizer settings.';
        });
      }
    }
  }

  String _bandKey(double frequency) => frequency.toStringAsFixed(3);

  String _frequencyLabel(double frequency) => frequency >= 1000
      ? '${(frequency / 1000).toStringAsFixed(frequency >= 10000 ? 0 : 1)} kHz'
      : '${frequency.round()} Hz';

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: pulseMuted.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primary
                        .withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: Icon(
                    Icons.graphic_eq_rounded,
                    color: Theme.of(context).colorScheme.primary,
                    size: 25,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Equalizer',
                        style: TextStyle(
                          color: pulseText,
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      SizedBox(height: 3),
                      Text(
                        'Shape the sound to your taste',
                        style: TextStyle(color: pulseMuted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close equalizer',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, color: pulseMuted),
                ),
              ],
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 10),
                child: Text(
                  _error!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ),
            if (_loading)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 40),
                child: Center(
                  child: CircularProgressIndicator(
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              )
            else if (_parameters != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                decoration: BoxDecoration(
                  color: pulseSurface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.06),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary
                            .withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        _enabled
                            ? Icons.graphic_eq_rounded
                            : Icons.graphic_eq_outlined,
                        color: Theme.of(context).colorScheme.primary,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Sound effects',
                            style: TextStyle(
                              color: pulseText,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          SizedBox(height: 3),
                          Text(
                            'Apply your equalizer settings',
                            style: TextStyle(color: pulseMuted, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: _enabled,
                      onChanged: _setEnabled,
                      activeThumbColor: Theme.of(context).colorScheme.primary,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'PRESETS',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.1,
                      ),
                    ),
                  ),
                  if (_selectedPreset != null)
                    Text(
                      _selectedPreset!,
                      style: const TextStyle(color: pulseMuted, fontSize: 11),
                    ),
                  TextButton(
                    onPressed: _resetBands,
                    child: const Text('Reset'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final preset in _equalizerPresets)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(preset.name),
                          selected: _selectedPreset == preset.name,
                          selectedColor: Theme.of(context).colorScheme.primary,
                          backgroundColor: pulseSurface,
                          side: BorderSide(
                            color: _selectedPreset == preset.name
                                ? Theme.of(context).colorScheme.primary
                                : Colors.white.withValues(alpha: 0.08),
                          ),
                          labelStyle: TextStyle(
                            color: _selectedPreset == preset.name
                                ? Colors.white
                                : pulseMuted,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                          onSelected: (_) => _applyPreset(preset),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Container(
                height: 222,
                padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
                decoration: BoxDecoration(
                  color: pulseSurface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.06),
                  ),
                ),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final band in _parameters!.bands)
                        SizedBox(
                          width: 58,
                          child: _EqualizerBandControl(
                            band: band,
                            value: _gains[band.index] ?? band.gain,
                            minimum: _parameters!.minDecibels,
                            maximum: _parameters!.maxDecibels,
                            frequencyLabel: _frequencyLabel(
                              band.centerFrequency,
                            ),
                            onChanged: (gain) {
                              setState(() {
                                _gains[band.index] = gain;
                                _selectedPreset = null;
                              });
                            },
                            onChangeEnd: (gain) => _setGain(band, gain),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 14,
                    color: pulseMuted.withValues(alpha: 0.7),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _enabled ? 'Equalizer is active' : 'Equalizer is bypassed',
                    style: const TextStyle(color: pulseMuted, fontSize: 11),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class _EqualizerPreset {
  const _EqualizerPreset(this.name, this.gains);

  final String name;
  final List<double> gains;

  double gainAt(double frequency) {
    const frequencies = [60.0, 250.0, 1000.0, 4000.0, 16000.0];
    final safeFrequency = frequency.clamp(frequencies.first, frequencies.last);
    for (var index = 0; index < frequencies.length - 1; index++) {
      if (safeFrequency <= frequencies[index + 1]) {
        final lowerLog = math.log(frequencies[index]);
        final upperLog = math.log(frequencies[index + 1]);
        final fraction =
            (math.log(safeFrequency) - lowerLog) / (upperLog - lowerLog);
        return gains[index] + (gains[index + 1] - gains[index]) * fraction;
      }
    }
    return gains.last;
  }
}

const _equalizerPresets = [
  _EqualizerPreset('Flat', [0, 0, 0, 0, 0]),
  _EqualizerPreset('Bass boost', [6, 4, 1, 0, 0]),
  _EqualizerPreset('Vocal', [-2, 0, 3, 2, -1]),
  _EqualizerPreset('Treble', [0, 0, 1, 4, 6]),
  _EqualizerPreset('Rock', [4, 2, -1, 2, 4]),
];

class _EqualizerBandControl extends StatelessWidget {
  const _EqualizerBandControl({
    required this.band,
    required this.value,
    required this.minimum,
    required this.maximum,
    required this.frequencyLabel,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final PulseEqualizerBand band;
  final double value;
  final double minimum;
  final double maximum;
  final String frequencyLabel;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Text(
        '${value >= 0 ? '+' : ''}${value.toStringAsFixed(1)}',
        style: TextStyle(
          color: Theme.of(context).colorScheme.primary,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 4),
      SizedBox(
        width: 38,
        height: 142,
        child: RotatedBox(
          quarterTurns: 3,
          child: SizedBox(
            width: 142,
            height: 38,
            child: SliderTheme(
              data: Theme.of(context).sliderTheme.copyWith(
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
              ),
              child: Slider(
                min: minimum,
                max: maximum,
                value: value.clamp(minimum, maximum),
                onChanged: onChanged,
                onChangeEnd: onChangeEnd,
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 5),
      Text(
        frequencyLabel,
        maxLines: 1,
        style: const TextStyle(color: pulseMuted, fontSize: 10),
      ),
    ],
  );
}
