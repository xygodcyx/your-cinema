import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/core/platform/native_bridge.dart';
import 'package:your_cinema/ui/widgets/player_gesture_math.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlayerGestureMath', () {
    test('classifies double-tap zones into rewind / play / forward', () {
      expect(
        PlayerGestureMath.classifyDoubleTapZone(40, 400),
        PlayerDoubleTapZone.rewind,
      );
      expect(
        PlayerGestureMath.classifyDoubleTapZone(200, 400),
        PlayerDoubleTapZone.togglePlay,
      );
      expect(
        PlayerGestureMath.classifyDoubleTapZone(350, 400),
        PlayerDoubleTapZone.forward,
      );
    });

    test('classifies vertical drag left=brightness, right=system volume', () {
      expect(
        PlayerGestureMath.classifyVerticalDragZone(100, 400),
        PlayerVerticalDragZone.brightness,
      );
      expect(
        PlayerGestureMath.classifyVerticalDragZone(300, 400),
        PlayerVerticalDragZone.volume,
      );
    });

    test('adjusts normalized brightness/volume upward and clamps cleanly', () {
      final louder = PlayerGestureMath.adjustNormalizedValue(
        baseValue: 0.4,
        totalDeltaY: -80,
        areaHeight: 300,
      );
      expect(louder, greaterThan(0.75));
      expect(louder, lessThanOrEqualTo(1.0));

      final muted = PlayerGestureMath.adjustNormalizedValue(
        baseValue: 0.2,
        totalDeltaY: 400,
        areaHeight: 300,
      );
      expect(muted, 0.0);

      final minBright = PlayerGestureMath.adjustNormalizedValue(
        baseValue: 0.2,
        totalDeltaY: 400,
        areaHeight: 300,
        minValue: 0.01,
      );
      expect(minBright, 0.01);
    });

    test('computes horizontal seek target and clamps within duration', () {
      final forward = PlayerGestureMath.computeSeekTarget(
        startPosition: const Duration(seconds: 60),
        totalDeltaX: 100,
        areaWidth: 400,
        duration: const Duration(minutes: 40),
      );
      expect(forward, const Duration(seconds: 90));

      final clampedStart = PlayerGestureMath.computeSeekTarget(
        startPosition: const Duration(seconds: 5),
        totalDeltaX: -400,
        areaWidth: 400,
        duration: const Duration(minutes: 10),
      );
      expect(clampedStart, Duration.zero);

      final clampedEnd = PlayerGestureMath.computeSeekTarget(
        startPosition: const Duration(seconds: 590),
        totalDeltaX: 400,
        areaWidth: 400,
        duration: const Duration(seconds: 600),
      );
      expect(clampedEnd, const Duration(seconds: 600));
    });

    test('long-press boost switches to 2.0x normally and 3.0x when >= 2.0x', () {
      expect(PlayerGestureMath.longPressBoostSpeed(1.0), 2.0);
      expect(PlayerGestureMath.longPressBoostSpeed(1.5), 2.0);
      expect(PlayerGestureMath.longPressBoostSpeed(2.0), 3.0);
    });
  });

  group('NativeBridge system volume & brightness channel', () {
    const channel = MethodChannel('com.xygodcyx.your_cinema/native');
    final recorded = <MethodCall>[];
    var mockSystemVol = 0.4;
    var mockBrightness = 0.6;

    setUp(() {
      recorded.clear();
      mockSystemVol = 0.4;
      mockBrightness = 0.6;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        recorded.add(call);
        switch (call.method) {
          case 'getSystemVolume':
            return mockSystemVol;
          case 'setSystemVolume':
            mockSystemVol = (call.arguments['volume'] as num).toDouble();
            return true;
          case 'getScreenBrightness':
            return mockBrightness;
          case 'setScreenBrightness':
            mockBrightness = (call.arguments['brightness'] as num).toDouble();
            return true;
          case 'resetScreenBrightness':
            mockBrightness = -1.0;
            return true;
        }
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('reads & sets real system volume and window brightness via native channel', () async {
      expect(await NativeBridge.getSystemVolume(), closeTo(0.4, 0.001));
      expect(await NativeBridge.setSystemVolume(0.85), isTrue);
      expect(await NativeBridge.getSystemVolume(), closeTo(0.85, 0.001));

      expect(await NativeBridge.getScreenBrightness(), closeTo(0.6, 0.001));
      expect(await NativeBridge.setScreenBrightness(0.25), isTrue);
      expect(await NativeBridge.getScreenBrightness(), closeTo(0.25, 0.001));

      await NativeBridge.resetScreenBrightness();
      expect(recorded.last.method, 'resetScreenBrightness');
    });
  });
}
