import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulse/services/equalizer_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'equalizer service reads bands and sends session-scoped changes',
    () async {
      const channel = MethodChannel('com.pulse/equalizer');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'getParameters') {
              return {
                'enabled': true,
                'minDecibels': -15.0,
                'maxDecibels': 15.0,
                'bands': [
                  {
                    'index': 0,
                    'lowerFrequency': 0.0,
                    'upperFrequency': 120.0,
                    'centerFrequency': 60.0,
                    'gain': 1.5,
                  },
                ],
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final equalizer = PulseEqualizer();
      final parameters = await equalizer.getParameters(47);
      await equalizer.setEnabled(47, false);
      await equalizer.setBandGain(audioSessionId: 47, bandIndex: 0, gain: -2.5);

      expect(parameters.enabled, isTrue);
      expect(parameters.minDecibels, -15);
      expect(parameters.maxDecibels, 15);
      expect(parameters.bands.single.centerFrequency, 60);
      expect(calls.map((call) => call.method), [
        'getParameters',
        'setEnabled',
        'setBandGain',
      ]);
      expect(calls.last.arguments, {
        'audioSessionId': 47,
        'bandIndex': 0,
        'gain': -2.5,
      });
    },
  );
}
