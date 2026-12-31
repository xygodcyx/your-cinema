import 'package:flutter/services.dart';

class NativeBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.xygodcyx.your_cinema/native',
  );

  static Future<bool> acquireMulticastLock() async {
    try {
      final result = await _channel.invokeMethod<bool>('acquireMulticastLock');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> releaseMulticastLock() async {
    try {
      await _channel.invokeMethod<bool>('releaseMulticastLock');
    } catch (_) {}
  }

  static Future<void> setKeepScreenOn(bool enabled) async {
    try {
      await _channel.invokeMethod<bool>('setKeepScreenOn', {
        'enabled': enabled,
      });
    } catch (_) {}
  }
}
