import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../app_version.dart';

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

  /// 读取当前安装包版本号与 CPU 架构信息
  static Future<({String version, String buildNumber, List<String> abis})>
      getAppInfo() async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>('getAppInfo');
      if (map != null) {
        final rawVer = (map['version'] ?? '').toString().trim();
        final buildNum = (map['buildNumber'] ?? '').toString().trim();
        final rawAbis = map['abis'];
        final abis = rawAbis is List
            ? rawAbis.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
            : const <String>[];
        if (rawVer.isNotEmpty) {
          return (version: rawVer, buildNumber: buildNum, abis: abis);
        }
      }
    } catch (_) {}

    final fallbackVer = kCompiledAppVersion.trim().isNotEmpty
        ? kCompiledAppVersion.trim()
        : kFallbackAppVersion;
    return (version: fallbackVer, buildNumber: '', abis: const <String>[]);
  }

  /// 触发安装包安装/更新：
  /// - Android：通过 FileProvider 拉起系统 APK 安装器（无未知来源权限时返回 `need_permission`）；
  /// - macOS：直接挂载 `.dmg` 或打开 `.zip`；
  /// - Windows：若当前为可写便携目录，启动独立更新脚本静默解压覆盖并重启，否则在资源管理器定位安装包。
  static Future<String> installUpdatePackage(String filePath) async {
    if (filePath.trim().isEmpty) return 'failed';
    try {
      if (Platform.isAndroid || Platform.isMacOS) {
        final res = await _channel.invokeMethod<String>(
          'installUpdatePackage',
          {'path': filePath},
        );
        return res ?? 'failed';
      }
      if (Platform.isWindows) {
        return await _installWindowsPackage(filePath);
      }
    } catch (_) {}
    return 'failed';
  }

  static Future<String> _installWindowsPackage(String filePath) async {
    try {
      final exePath = Platform.resolvedExecutable;
      final exeName = p.basename(exePath).toLowerCase();
      final appDir = p.dirname(exePath);

      if (filePath.toLowerCase().endsWith('.zip') &&
          exeName == 'your_cinema.exe') {
        final probeFile = File(p.join(appDir, '.update_write_test'));
        var writable = false;
        try {
          await probeFile.writeAsString('ok');
          await probeFile.delete();
          writable = true;
        } catch (_) {
          writable = false;
        }

        if (writable) {
          final scriptPath = p.join(
            p.dirname(filePath),
            'apply_your_cinema_update.ps1',
          );
          final escapedZip = filePath.replaceAll("'", "''");
          final escapedDir = appDir.replaceAll("'", "''");
          final escapedExe = exePath.replaceAll("'", "''");
          final escapedScript = scriptPath.replaceAll("'", "''");
          final currentPid = pid;
          final script = '''
Wait-Process -Id $currentPid -Timeout 15 -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 400
\$stage = Join-Path \$env:TEMP ("yc_upd_" + [guid]::NewGuid().ToString("N"))
Expand-Archive -Path '$escapedZip' -DestinationPath \$stage -Force
Copy-Item -Path (Join-Path \$stage '*') -Destination '$escapedDir' -Recurse -Force
Remove-Item -Path \$stage -Recurse -Force -ErrorAction SilentlyContinue
Start-Process -FilePath '$escapedExe'
Remove-Item -Path '$escapedScript' -Force -ErrorAction SilentlyContinue
''';
          await File(scriptPath).writeAsString(script);
          await Process.start(
            'powershell',
            [
              '-NoProfile',
              '-WindowStyle',
              'Hidden',
              '-ExecutionPolicy',
              'Bypass',
              '-File',
              scriptPath,
            ],
            mode: ProcessStartMode.detached,
          );
          Future<void>.delayed(
            const Duration(milliseconds: 350),
            () => exit(0),
          );
          return 'restarting';
        }
      }

      await Process.start(
        'explorer.exe',
        ['/select,', filePath],
        mode: ProcessStartMode.detached,
      );
      return 'started';
    } catch (_) {
      return 'failed';
    }
  }

  /// 切换桌面端原生窗口全屏（macOS）
  static Future<void> setDesktopFullscreen(bool enabled) async {
    if (!Platform.isMacOS) return;
    try {
      await _channel.invokeMethod<bool>('setFullscreen', {
        'enabled': enabled,
      });
    } catch (_) {}
  }

  /// 调用系统默认浏览器打开外部链接
  static Future<bool> openUrl(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return false;
    try {
      if (Platform.isAndroid || Platform.isMacOS) {
        final ok = await _channel.invokeMethod<bool>('openUrl', {
          'url': trimmed,
        });
        return ok ?? false;
      }
      if (Platform.isWindows) {
        await Process.start(
          'cmd',
          ['/c', 'start', '', trimmed],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
      if (Platform.isLinux) {
        await Process.start(
          'xdg-open',
          [trimmed],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
    } catch (_) {}
    return false;
  }
}
