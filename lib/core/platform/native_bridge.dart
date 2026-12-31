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

  /// 读取系统媒体音量（0.0..1.0），不支持的平台返回 null
  static Future<double?> getSystemVolume() async {
    try {
      final value = await _channel.invokeMethod<num>('getSystemVolume');
      return value?.toDouble().clamp(0.0, 1.0);
    } catch (_) {
      return null;
    }
  }

  /// 调节系统媒体音量（0.0..1.0），返回是否成功调用系统音量接口
  static Future<bool> setSystemVolume(
    double volume, {
    bool showUi = false,
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>('setSystemVolume', {
        'volume': volume.clamp(0.0, 1.0),
        'showUi': showUi,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 读取当前窗口/系统屏幕亮度（0.0..1.0），不支持的平台返回 null
  static Future<double?> getScreenBrightness() async {
    try {
      final value = await _channel.invokeMethod<num>('getScreenBrightness');
      return value?.toDouble().clamp(0.01, 1.0);
    } catch (_) {
      return null;
    }
  }

  /// 设置当前播放窗口亮度（0.01..1.0），返回是否成功调用原生接口
  static Future<bool> setScreenBrightness(double brightness) async {
    try {
      final ok = await _channel.invokeMethod<bool>('setScreenBrightness', {
        'brightness': brightness.clamp(0.01, 1.0),
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 退出播放器时恢复系统默认亮度策略
  static Future<void> resetScreenBrightness() async {
    try {
      await _channel.invokeMethod<bool>('resetScreenBrightness');
    } catch (_) {}
  }

  /// 申请系统通知权限（Android 13+ / macOS）
  static Future<bool> requestNotificationPermission() async {
    try {
      final ok =
          await _channel.invokeMethod<bool>('requestNotificationPermission');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static final Map<String, int> _recentNotificationMs = {};

  /// 清空内存通知去重记录（供测试使用）
  static void clearNotificationDedupCache() => _recentNotificationMs.clear();

  /// 发送本地系统通知（带同文案时间窗去重，避免重复弹出相同通知）
  static Future<bool> showLocalNotification({
    required int id,
    required String title,
    required String body,
    Duration dedupWindow = const Duration(minutes: 10),
  }) async {
    final key = '${title.trim()}|${body.trim()}';
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _recentNotificationMs[key];
    if (last != null && now - last < dedupWindow.inMilliseconds) {
      return false;
    }
    _recentNotificationMs[key] = now;
    if (_recentNotificationMs.length > 64) {
      final cutoff = now - dedupWindow.inMilliseconds;
      _recentNotificationMs.removeWhere((_, ts) => ts < cutoff);
    }

    try {
      final ok = await _channel.invokeMethod<bool>('showNotification', {
        'id': id,
        'title': title,
        'body': body,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
