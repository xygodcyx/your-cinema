import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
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
            ? rawAbis
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList()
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

  /// 冷重启应用（用于 Shorebird 热更新补丁立即生效）
  static Future<bool> restartApp() async {
    try {
      if (Platform.isAndroid || Platform.isMacOS) {
        final ok = await _channel.invokeMethod<bool>('restartApp');
        return ok ?? false;
      }
      if (Platform.isWindows) {
        return await _restartWindowsApp();
      }
    } catch (_) {}
    return false;
  }

  /// 触发安装包安装/更新：
  /// - Android：通过 FileProvider 拉起系统 APK 安装器（无未知来源权限时返回 `need_permission`）；
  /// - macOS：通过脱离会话的后台脚本静默解压 .zip / 挂载 .dmg、原子备份覆盖当前 `.app` 并重启；
  /// - Windows：通过 UTF-16LE `-EncodedCommand` 与就绪握手校验启动独立更新进程，
  ///   等待文件锁释放后覆盖并重启，失败时绝不无声闪退。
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

  /// 将 PowerShell 脚本编码为 UTF-16LE Base64（专供 `-EncodedCommand` 使用，彻底规避中文路径 GBK 乱码）
  @visibleForTesting
  static String encodePowerShellCommand(String script) {
    final units = script.codeUnits;
    final bytes = Uint8List(units.length * 2);
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < units.length; i++) {
      data.setUint16(i * 2, units[i], Endian.little);
    }
    return base64Encode(bytes);
  }

  @visibleForTesting
  static String psQuote(String value) => "'${value.replaceAll("'", "''")}'";

  @visibleForTesting
  static String buildWindowsUpdateScript({
    required int parentPid,
    required String zipPath,
    required String appDir,
    required String exePath,
    required String readyFlagPath,
    required String logPath,
  }) {
    return '''
\$ErrorActionPreference = 'Stop'
\$parentPid = $parentPid
\$zipPath = ${psQuote(zipPath)}
\$appDir = ${psQuote(appDir)}
\$exePath = ${psQuote(exePath)}
\$readyFlag = ${psQuote(readyFlagPath)}
\$logPath = ${psQuote(logPath)}

function Write-Log([string]\$msg) {
  try {
    \$ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff')
    [System.IO.File]::AppendAllText(\$logPath, "[\$ts] \$msg`r`n", [System.Text.UTF8Encoding]::new(\$false))
  } catch {}
}

\$stage = Join-Path \$env:TEMP ('yc_upd_' + [guid]::NewGuid().ToString('N'))

try {
  [System.IO.File]::WriteAllText(\$readyFlag, 'ready', [System.Text.UTF8Encoding]::new(\$false))
  Write-Log "Updater started (pid=\$PID, parent=\$parentPid)"
  Write-Log "Zip=\$zipPath, AppDir=\$appDir"

  Wait-Process -Id \$parentPid -Timeout 25 -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 500

  for (\$i = 0; \$i -lt 30; \$i++) {
    try {
      if (Test-Path -LiteralPath \$exePath) {
        \$fs = [System.IO.File]::Open(\$exePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        \$fs.Close()
      }
      break
    } catch {
      Start-Sleep -Milliseconds 500
    }
  }

  Add-Type -AssemblyName System.IO.Compression.FileSystem
  [System.IO.Directory]::CreateDirectory(\$stage) | Out-Null
  [System.IO.Compression.ZipFile]::ExtractToDirectory(\$zipPath, \$stage)

  \$exeItem = Get-ChildItem -LiteralPath \$stage -Filter 'your_cinema.exe' -File -Recurse | Select-Object -First 1
  if (\$null -eq \$exeItem) {
    throw '安装包内未找到 your_cinema.exe'
  }
  \$srcRoot = \$exeItem.DirectoryName
  Write-Log "Extracted source root=\$srcRoot"

  \$oldAssets = Join-Path \$appDir 'data\\flutter_assets'
  if (Test-Path -LiteralPath \$oldAssets) {
    try {
      Remove-Item -LiteralPath \$oldAssets -Recurse -Force -ErrorAction SilentlyContinue
    } catch {}
  }

  \$srcRootTrim = \$srcRoot.TrimEnd('\\')
  Get-ChildItem -LiteralPath \$srcRoot -Recurse -Force | ForEach-Object {
    \$rel = \$_.FullName.Substring(\$srcRootTrim.Length).TrimStart('\\')
    \$dest = Join-Path \$appDir \$rel
    if (\$_.PSIsContainer) {
      [System.IO.Directory]::CreateDirectory(\$dest) | Out-Null
    } else {
      \$destParent = [System.IO.Path]::GetDirectoryName(\$dest)
      if (\$destParent) {
        [System.IO.Directory]::CreateDirectory(\$destParent) | Out-Null
      }
      \$copied = \$false
      for (\$r = 0; \$r -lt 15; \$r++) {
        try {
          [System.IO.File]::Copy(\$_.FullName, \$dest, \$true)
          \$copied = \$true
          break
        } catch {
          Start-Sleep -Milliseconds 400
        }
      }
      if (-not \$copied) {
        throw "无法覆盖文件: \$dest"
      }
      try { Unblock-File -LiteralPath \$dest -ErrorAction SilentlyContinue } catch {}
    }
  }

  Write-Log 'Copy complete, relaunching...'
  Start-Process -FilePath \$exePath -WorkingDirectory \$appDir
  Write-Log 'Relaunch triggered successfully.'
} catch {
  \$errText = \$_.Exception.Message
  Write-Log "Update failed: \$errText"
  try {
    if (Test-Path -LiteralPath \$exePath) {
      Start-Process -FilePath \$exePath -WorkingDirectory \$appDir
    }
  } catch {}
  try {
    \$wshell = New-Object -ComObject WScript.Shell
    \$wshell.Popup("自动更新失败：\$errText`n日志：\$logPath", 0, 'Your Cinema 更新失败', 16) | Out-Null
  } catch {}
} finally {
  Remove-Item -LiteralPath \$stage -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath \$readyFlag -Force -ErrorAction SilentlyContinue
}
''';
  }

  @visibleForTesting
  static String buildWindowsRestartScript({
    required int parentPid,
    required String appDir,
    required String exePath,
    required String readyFlagPath,
  }) {
    return '''
\$ErrorActionPreference = 'SilentlyContinue'
\$readyFlag = ${psQuote(readyFlagPath)}
[System.IO.File]::WriteAllText(\$readyFlag, 'ready', [System.Text.UTF8Encoding]::new(\$false))
Wait-Process -Id $parentPid -Timeout 15 -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 350
Start-Process -FilePath ${psQuote(exePath)} -WorkingDirectory ${psQuote(appDir)}
Remove-Item -LiteralPath \$readyFlag -Force -ErrorAction SilentlyContinue
''';
  }

  static Future<bool> _waitForReadyFlag(
    File flagFile, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (await flagFile.exists()) return true;
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    return await flagFile.exists();
  }

  static Future<bool> _launchWindowsPowerShell(
    String script,
    File readyFlagFile,
  ) async {
    try {
      if (await readyFlagFile.exists()) {
        await readyFlagFile.delete();
      }
      final encoded = encodePowerShellCommand(script);
      await Process.start(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-WindowStyle',
          'Hidden',
          '-ExecutionPolicy',
          'Bypass',
          '-EncodedCommand',
          encoded,
        ],
        mode: ProcessStartMode.detached,
      );
      return await _waitForReadyFlag(readyFlagFile);
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _restartWindowsApp() async {
    try {
      final exePath = Platform.resolvedExecutable;
      final appDir = p.dirname(exePath);
      final readyFlag = File(
        p.join(Directory.systemTemp.path, 'yc_restart_ready_$pid.flag'),
      );
      final script = buildWindowsRestartScript(
        parentPid: pid,
        appDir: appDir,
        exePath: exePath,
        readyFlagPath: readyFlag.path,
      );
      final started = await _launchWindowsPowerShell(script, readyFlag);
      if (!started) return false;
      Future<void>.delayed(
        const Duration(milliseconds: 150),
        () => exit(0),
      );
      return true;
    } catch (_) {
      return false;
    }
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
          final readyFlag = File(
            p.join(p.dirname(filePath), 'yc_upd_ready_$pid.flag'),
          );
          final logPath = p.join(
            Directory.systemTemp.path,
            'your_cinema_update.log',
          );
          final script = buildWindowsUpdateScript(
            parentPid: pid,
            zipPath: filePath,
            appDir: appDir,
            exePath: exePath,
            readyFlagPath: readyFlag.path,
            logPath: logPath,
          );
          final started = await _launchWindowsPowerShell(script, readyFlag);
          if (started) {
            Future<void>.delayed(
              const Duration(milliseconds: 180),
              () => exit(0),
            );
            return 'restarting';
          }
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
