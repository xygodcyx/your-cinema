import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';

import '../core/app_version.dart';
import '../core/platform/native_bridge.dart';

class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
  });

  final String name;
  final String downloadUrl;
  final int size;

  String get formattedSize {
    if (size <= 0) return '';
    final mb = size / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
    final kb = size / 1024;
    return '${kb.toStringAsFixed(0)} KB';
  }
}

class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.version,
    required this.title,
    required this.notes,
    required this.htmlUrl,
    required this.publishedAt,
    required this.assets,
  });

  final String tagName;
  final String version;
  final String title;
  final String notes;
  final String htmlUrl;
  final String publishedAt;
  final List<ReleaseAsset> assets;

  static String normalizeVersion(String raw) {
    var v = raw.trim();
    if (v.startsWith('v') || v.startsWith('V')) {
      v = v.substring(1);
    }
    final plusIdx = v.indexOf('+');
    if (plusIdx >= 0) {
      v = v.substring(0, plusIdx);
    }
    return v.trim();
  }

  /// 语义化版本对比：返回 >0 表示 a > b，0 表示相等，<0 表示 a < b
  static int compareSemVer(String a, String b) {
    final cleanA = normalizeVersion(a);
    final cleanB = normalizeVersion(b);
    if (cleanA == cleanB) return 0;

    final splitA = cleanA.split('-');
    final splitB = cleanB.split('-');
    final coreA = splitA.first.split('.');
    final coreB = splitB.first.split('.');
    final maxLen = coreA.length > coreB.length ? coreA.length : coreB.length;

    for (var i = 0; i < maxLen; i++) {
      final numA = i < coreA.length ? (int.tryParse(coreA[i]) ?? 0) : 0;
      final numB = i < coreB.length ? (int.tryParse(coreB[i]) ?? 0) : 0;
      if (numA != numB) return numA.compareTo(numB);
    }

    // 正式版高于同版本号的预发布版（如 1.4.0 > 1.4.0-rc.1）
    final hasPreA = splitA.length > 1;
    final hasPreB = splitB.length > 1;
    if (!hasPreA && hasPreB) return 1;
    if (hasPreA && !hasPreB) return -1;
    if (hasPreA && hasPreB) {
      return splitA.sublist(1).join('-').compareTo(splitB.sublist(1).join('-'));
    }
    return 0;
  }

  /// 解析 GitHub Release 中的 SHA256SUMS.txt 校验清单
  static Map<String, String> parseSha256Sums(String text) {
    final out = <String, String>{};
    for (final line in text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(trimmed);
      if (m != null) {
        final hash = m.group(1)!.toLowerCase();
        final fileName = m.group(2)!.trim();
        if (fileName.isNotEmpty) {
          out[fileName] = hash;
        }
      }
    }
    return out;
  }

  /// 根据运行平台与设备 ABI 自动匹配最合适的安装包资产
  static ReleaseAsset? selectBestAsset(
    List<ReleaseAsset> assets, {
    required String platformName,
    List<String> abis = const [],
  }) {
    if (assets.isEmpty) return null;
    final lowerPlatform = platformName.toLowerCase();

    ReleaseAsset? findWhere(bool Function(String lowerName) test) {
      for (final a in assets) {
        if (test(a.name.toLowerCase())) return a;
      }
      return null;
    }

    if (lowerPlatform == 'android') {
      final lowerAbis = abis.map((e) => e.toLowerCase()).toList();
      if (lowerAbis.contains('arm64-v8a')) {
        final arm64 = findWhere(
          (n) => n.endsWith('.apk') && n.contains('arm64-v8a'),
        );
        if (arm64 != null) return arm64;
      }
      if (lowerAbis.contains('armeabi-v7a')) {
        final armv7 = findWhere(
          (n) => n.endsWith('.apk') && n.contains('armeabi-v7a'),
        );
        if (armv7 != null) return armv7;
      }
      return findWhere((n) => n.endsWith('.apk') && n.contains('universal')) ??
          findWhere((n) => n.endsWith('.apk') && n.contains('arm64')) ??
          findWhere((n) => n.endsWith('.apk'));
    }

    if (lowerPlatform == 'macos') {
      // 端内自动更新优先选择 .zip（静默 ditto 解压，不挂 DMG、不弹 Finder 窗口），无 .zip 时兜底 .dmg
      return findWhere((n) => n.contains('macos') && n.endsWith('.zip')) ??
          findWhere((n) => n.endsWith('.dmg'));
    }

    if (lowerPlatform == 'windows') {
      return findWhere((n) => n.contains('windows') && n.endsWith('.zip')) ??
          findWhere((n) => n.contains('windows') && n.endsWith('.exe')) ??
          findWhere((n) => n.endsWith('.msix'));
    }

    return null;
  }

  ReleaseAsset? get sha256Asset {
    for (final a in assets) {
      if (a.name.toLowerCase() == 'sha256sums.txt') return a;
    }
    return null;
  }

  static AppReleaseInfo? fromGitHubJson(Map<String, dynamic> json) {
    final tagName = (json['tag_name'] ?? '').toString().trim();
    if (tagName.isEmpty) return null;
    final version = normalizeVersion(tagName);
    if (version.isEmpty) return null;

    final rawAssets = json['assets'];
    final assets = <ReleaseAsset>[];
    if (rawAssets is List) {
      for (final item in rawAssets) {
        if (item is! Map) continue;
        final name = (item['name'] ?? '').toString().trim();
        final url = (item['browser_download_url'] ?? '').toString().trim();
        final size = (item['size'] as num?)?.toInt() ?? 0;
        if (name.isNotEmpty && url.isNotEmpty) {
          assets.add(ReleaseAsset(name: name, downloadUrl: url, size: size));
        }
      }
    }

    return AppReleaseInfo(
      tagName: tagName,
      version: version,
      title: (json['name'] ?? tagName).toString().trim(),
      notes: (json['body'] ?? '').toString().trim(),
      htmlUrl: (json['html_url'] ??
              'https://github.com/$kGithubOwner/$kGithubRepo/releases/tag/$tagName')
          .toString()
          .trim(),
      publishedAt: (json['published_at'] ?? '').toString().trim(),
      assets: assets,
    );
  }
}

/// 双轨应用更新服务：
/// 1. Shorebird Code Push 真热更新（Android / macOS / Windows）：
///    日常 Dart 代码与资源变动后台静默下发增量补丁，免重装、重启即生效；
/// 2. GitHub Releases 整包更新兜底：
///    仅在原生代码或引擎大版本升级时拉取对应平台安装包并静默覆盖重启。
class AppUpdateService extends ChangeNotifier {
  AppUpdateService({
    Dio? dio,
    ShorebirdUpdater? shorebirdUpdater,
    this.owner = kGithubOwner,
    this.repo = kGithubRepo,
    this.autoCheckCooldown = const Duration(hours: 6),
    this.hotPatchCooldown = const Duration(minutes: 2),
    this.hotPatchPollInterval = const Duration(minutes: 3),
    this.platformOverride,
    String? apiBaseUrl,
  })  : _ownsDio = dio == null,
        _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 25),
              ),
            ),
        _shorebirdUpdater =
            shorebirdUpdater ?? (kReleaseMode ? ShorebirdUpdater() : null),
        _apiBaseUrl = (apiBaseUrl ?? 'https://api.github.com')
            .replaceAll(RegExp(r'/+$'), '');

  static const String _prefIgnoredVersionKey = 'yc_update_ignored_version';
  static const String _prefLastAutoCheckKey = 'yc_update_last_auto_check_ms';

  final bool _ownsDio;
  final Dio _dio;
  final ShorebirdUpdater? _shorebirdUpdater;
  final String owner;
  final String repo;
  final Duration autoCheckCooldown;
  final Duration hotPatchCooldown;
  final Duration hotPatchPollInterval;
  final String? platformOverride;
  final String _apiBaseUrl;

  final StreamController<AppReleaseInfo> _autoPromptController =
      StreamController<AppReleaseInfo>.broadcast();
  final StreamController<int?> _hotPatchReadyController =
      StreamController<int?>.broadcast();

  String _currentVersion = kCompiledAppVersion.trim().isNotEmpty
      ? kCompiledAppVersion.trim()
      : kFallbackAppVersion;
  List<String> _deviceAbis = const [];
  String _ignoredVersion = '';
  int _lastAutoCheckMs = 0;
  int _lastHotPatchCheckMs = 0;
  String _promptedVersionThisSession = '';
  int? _notifiedHotPatchNumber;
  bool _notifiedHotPatchRollback = false;

  int? _currentPatchNumber;
  int? _nextPatchNumber;
  bool _checkingHotPatch = false;
  bool _downloadingHotPatch = false;
  bool _patchRestartRequired = false;

  AppReleaseInfo? _latestRelease;
  bool _checking = false;
  bool _downloading = false;
  double _downloadProgress = 0;
  int _downloadedBytes = 0;
  int _totalBytes = 0;
  String? _downloadedFilePath;
  String? _downloadedVersion;
  bool _waitingInstallPermission = false;
  bool _restarting = false;
  String _errorMessage = '';

  Timer? _startupHotPatchTimer;
  Timer? _startupTimer;
  Timer? _hotPatchPollTimer;
  Timer? _hotPatchRetryTimer;
  int _hotPatchRetryAttempt = 0;
  CancelToken? _downloadCancelToken;

  static const List<int> _hotPatchRetrySeconds = [15, 45, 120, 300];

  String get currentVersion => _currentVersion;
  String get displayVersion => _currentPatchNumber != null
      ? '$_currentVersion · 补丁 #$_currentPatchNumber'
      : _currentVersion;
  List<String> get deviceAbis => _deviceAbis;
  AppReleaseInfo? get latestRelease => _latestRelease;

  bool get hotUpdateSupported => _shorebirdUpdater?.isAvailable ?? false;
  int? get currentPatchNumber => _currentPatchNumber;
  int? get nextPatchNumber => _nextPatchNumber;
  bool get checkingHotPatch => _checkingHotPatch;
  bool get downloadingHotPatch => _downloadingHotPatch;
  bool get hasHotPatchReady => _patchRestartRequired;

  bool get checking => _checking || _checkingHotPatch || _downloadingHotPatch;
  bool get downloading => _downloading;
  double get downloadProgress => _downloadProgress;
  int get downloadedBytes => _downloadedBytes;
  int get totalBytes => _totalBytes;
  bool get waitingInstallPermission => _waitingInstallPermission;
  bool get restarting => _restarting;
  String get errorMessage => _errorMessage;

  Stream<AppReleaseInfo> get autoUpdateAvailable =>
      _autoPromptController.stream;
  Stream<int?> get hotPatchReadyStream => _hotPatchReadyController.stream;

  bool get hasUpdate {
    final rel = _latestRelease;
    if (rel == null) return false;
    return AppReleaseInfo.compareSemVer(rel.version, _currentVersion) > 0;
  }

  bool get hasAnyUpdate => hasUpdate || _patchRestartRequired;

  bool get hasReadyInstaller {
    final rel = _latestRelease;
    final path = _downloadedFilePath;
    if (rel == null || path == null || _downloadedVersion != rel.version) {
      return false;
    }
    return File(path).existsSync();
  }

  ReleaseAsset? get matchedAsset {
    final rel = _latestRelease;
    if (rel == null) return null;
    return AppReleaseInfo.selectBestAsset(
      rel.assets,
      platformName: _currentPlatformName(),
      abis: _deviceAbis,
    );
  }

  String _currentPlatformName() {
    if (platformOverride != null && platformOverride!.trim().isNotEmpty) {
      return platformOverride!.trim().toLowerCase();
    }
    if (Platform.isAndroid) return 'android';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    return Platform.operatingSystem;
  }

  Future<void> init({bool scheduleStartupCheck = true}) async {
    try {
      final info = await NativeBridge.getAppInfo();
      if (info.version.isNotEmpty) {
        _currentVersion = AppReleaseInfo.normalizeVersion(info.version);
      }
      _deviceAbis = info.abis;
    } catch (_) {}

    if (hotUpdateSupported) {
      await _refreshPatchNumbers();
      if (_currentPatchNumber != _nextPatchNumber) {
        _patchRestartRequired = true;
      }
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      _ignoredVersion = prefs.getString(_prefIgnoredVersionKey) ?? '';
      _lastAutoCheckMs = prefs.getInt(_prefLastAutoCheckKey) ?? 0;
    } catch (_) {}

    notifyListeners();

    if (scheduleStartupCheck) {
      if (hotUpdateSupported) {
        // 启动即异步检查，不阻塞首帧；短启动也不遗漏补丁检测
        _startupHotPatchTimer?.cancel();
        _startupHotPatchTimer = Timer(Duration.zero, () {
          unawaited(checkHotPatch(silent: true, autoDownload: true));
        });
        // 应用长时间停留前台时也周期性检查热更新，避免只在冷启动才检测
        _hotPatchPollTimer?.cancel();
        _hotPatchPollTimer = Timer.periodic(hotPatchPollInterval, (_) {
          if (_patchRestartRequired ||
              _checkingHotPatch ||
              _downloadingHotPatch) {
            return;
          }
          unawaited(checkHotPatch(silent: true, autoDownload: true));
        });
      }
      _startupTimer?.cancel();
      _startupTimer = Timer(const Duration(seconds: 4), () {
        unawaited(checkAutoIfDue());
      });
    }
    // 冷启动时若上次已下载完补丁但尚未重启，立即提示用户重启生效
    if (hotUpdateSupported && _patchRestartRequired) {
      _emitHotPatchReadyIfNeeded();
    }
  }

  Future<void> _refreshPatchNumbers() async {
    final updater = _shorebirdUpdater;
    if (updater == null || !updater.isAvailable) return;
    try {
      final current = await updater.readCurrentPatch();
      final next = await updater.readNextPatch();
      _currentPatchNumber = current?.number;
      _nextPatchNumber = next?.number;
    } catch (_) {}
  }

  void _emitHotPatchReadyIfNeeded() {
    if (!_patchRestartRequired || _hotPatchReadyController.isClosed) return;
    final nextNum = _nextPatchNumber;
    if (nextNum != null && nextNum != _currentPatchNumber) {
      if (_notifiedHotPatchNumber == nextNum) return;
      _notifiedHotPatchNumber = nextNum;
      _hotPatchReadyController.add(nextNum);
    } else {
      if (_notifiedHotPatchRollback) return;
      _notifiedHotPatchRollback = true;
      _hotPatchReadyController.add(null);
    }
  }

  void _resetHotPatchRetry() {
    _hotPatchRetryTimer?.cancel();
    _hotPatchRetryTimer = null;
    _hotPatchRetryAttempt = 0;
  }

  void _scheduleHotPatchRetry() {
    if (_hotPatchRetryTimer != null || !hotUpdateSupported) return;
    final idx =
        _hotPatchRetryAttempt.clamp(0, _hotPatchRetrySeconds.length - 1);
    final delay = Duration(seconds: _hotPatchRetrySeconds[idx]);
    _hotPatchRetryAttempt++;
    _hotPatchRetryTimer = Timer(delay, () {
      _hotPatchRetryTimer = null;
      if (_patchRestartRequired) return;
      unawaited(checkHotPatch(silent: true, autoDownload: true));
    });
  }

  /// 检查并自动静默下载 Shorebird 热更新补丁
  Future<({UpdateStatus status, bool restartRequired, String? error})>
      checkHotPatch({
    bool silent = true,
    bool autoDownload = true,
  }) async {
    final updater = _shorebirdUpdater;
    if (updater == null || !updater.isAvailable) {
      return (
        status: UpdateStatus.unavailable,
        restartRequired: false,
        error: null,
      );
    }
    if (_checkingHotPatch || _downloadingHotPatch) {
      return (
        status: _patchRestartRequired
            ? UpdateStatus.restartRequired
            : UpdateStatus.upToDate,
        restartRequired: _patchRestartRequired,
        error: null,
      );
    }

    _hotPatchRetryTimer?.cancel();
    _hotPatchRetryTimer = null;
    _checkingHotPatch = true;
    _lastHotPatchCheckMs = DateTime.now().millisecondsSinceEpoch;
    if (!silent) _errorMessage = '';
    notifyListeners();

    try {
      final status = await updater.checkForUpdate(track: UpdateTrack.stable);
      if (status == UpdateStatus.restartRequired) {
        await _refreshPatchNumbers();
        _patchRestartRequired = true;
        _resetHotPatchRetry();
        _checkingHotPatch = false;
        notifyListeners();
        _emitHotPatchReadyIfNeeded();
        return (
          status: UpdateStatus.restartRequired,
          restartRequired: true,
          error: null,
        );
      }

      if (status == UpdateStatus.outdated && autoDownload) {
        _checkingHotPatch = false;
        _downloadingHotPatch = true;
        notifyListeners();
        try {
          await updater.update(track: UpdateTrack.stable);
          await _refreshPatchNumbers();
          // checkForUpdate 已确认有新补丁且 update() 成功：补丁已落盘，必须提示重启生效
          _patchRestartRequired = true;
          _resetHotPatchRetry();
          _downloadingHotPatch = false;
          notifyListeners();
          _emitHotPatchReadyIfNeeded();
          return (
            status: UpdateStatus.restartRequired,
            restartRequired: true,
            error: null,
          );
        } on UpdateException catch (_) {
          final msg = '热更新拉取失败，请稍后重试';
          if (!silent) _errorMessage = msg;
          _scheduleHotPatchRetry();
          return (
            status: UpdateStatus.outdated,
            restartRequired: _patchRestartRequired,
            error: silent ? null : msg,
          );
        } finally {
          _downloadingHotPatch = false;
          notifyListeners();
        }
      }

      if (status == UpdateStatus.upToDate) {
        await _refreshPatchNumbers();
        _patchRestartRequired = _currentPatchNumber != _nextPatchNumber;
        if (_patchRestartRequired) {
          _resetHotPatchRetry();
          _emitHotPatchReadyIfNeeded();
        } else {
          _resetHotPatchRetry();
        }
      } else if (status == UpdateStatus.unavailable) {
        return (
          status: status,
          restartRequired: _patchRestartRequired,
          error: null,
        );
      } else if (status == UpdateStatus.outdated && !autoDownload) {
        _resetHotPatchRetry();
      }

      return (
        status: status,
        restartRequired: _patchRestartRequired,
        error: null,
      );
    } catch (_) {
      final msg = '热更新检查失败，请稍后重试';
      if (!silent) _errorMessage = msg;
      _scheduleHotPatchRetry();
      return (
        status: UpdateStatus.unavailable,
        restartRequired: _patchRestartRequired,
        error: silent ? null : msg,
      );
    } finally {
      _checkingHotPatch = false;
      notifyListeners();
    }
  }

  /// 应用启动或切回前台时静默按冷却间隔检查热更新与整包更新
  Future<void> checkAutoIfDue() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (hotUpdateSupported &&
        !_checkingHotPatch &&
        !_downloadingHotPatch &&
        now - _lastHotPatchCheckMs >= hotPatchCooldown.inMilliseconds) {
      unawaited(checkHotPatch(silent: true, autoDownload: true));
    }

    if (_checking || _downloading) return;
    if (now - _lastAutoCheckMs < autoCheckCooldown.inMilliseconds) return;
    await checkForUpdates(silent: true, includeHotPatch: false);
  }

  Future<
      ({
        bool hasUpdate,
        bool restartRequired,
        AppReleaseInfo? release,
        String? error,
      })> checkForUpdates({
    bool silent = false,
    bool includeHotPatch = true,
  }) async {
    if (_checking) {
      return (
        hasUpdate: hasUpdate,
        restartRequired: _patchRestartRequired,
        release: _latestRelease,
        error: null,
      );
    }
    _checking = true;
    if (!silent) _errorMessage = '';
    notifyListeners();

    var hotPatchReady = _patchRestartRequired;
    var hotPatchCheckedOk = false;
    String? hotPatchError;

    try {
      if (includeHotPatch) {
        if (hotUpdateSupported) {
          final hotRes = await checkHotPatch(
            silent: silent,
            autoDownload: true,
          );
          hotPatchReady = hotRes.restartRequired;
          hotPatchError = hotRes.error;
          hotPatchCheckedOk = hotRes.error == null &&
              hotRes.status != UpdateStatus.unavailable;
        } else if (!silent) {
          hotPatchError = '当前安装包不支持热更新，请确认安装的是正式发布版';
        }
      }

      try {
        final release = await _fetchLatestRelease();
        final now = DateTime.now().millisecondsSinceEpoch;
        if (silent) {
          _lastAutoCheckMs = now;
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setInt(_prefLastAutoCheckKey, now);
          } catch (_) {}
        }

        if (release != null) {
          _latestRelease = release;
          final newer =
              AppReleaseInfo.compareSemVer(release.version, _currentVersion) >
                  0;
          if (newer &&
              !hotPatchReady &&
              silent &&
              _ignoredVersion != release.version &&
              _promptedVersionThisSession != release.version) {
            _promptedVersionThisSession = release.version;
            if (!_autoPromptController.isClosed) {
              _autoPromptController.add(release);
            }
          }
          final effectiveError =
              (!silent && !newer && !hotPatchReady) ? hotPatchError : null;
          if (!silent) _errorMessage = effectiveError ?? '';
          return (
            hasUpdate: newer,
            restartRequired: hotPatchReady,
            release: release,
            error: effectiveError,
          );
        }
        return (
          hasUpdate: false,
          restartRequired: hotPatchReady,
          release: null,
          error: (hotPatchReady || hotPatchCheckedOk) ? null : hotPatchError,
        );
      } catch (_) {
        // 若 Shorebird 热更新检查本身已成功（含已是最新或补丁已就绪），
        // 不因 GitHub API 限流/波动向用户抛出误报错误。
        if (hotPatchReady || hotPatchCheckedOk) {
          if (!silent) _errorMessage = '';
          return (
            hasUpdate: hasUpdate,
            restartRequired: hotPatchReady,
            release: _latestRelease,
            error: null,
          );
        }
        final msg = hotPatchError ?? '检测更新失败，请稍后重试';
        if (!silent) _errorMessage = msg;
        return (
          hasUpdate: false,
          restartRequired: false,
          release: _latestRelease,
          error: msg,
        );
      }
    } finally {
      _checking = false;
      notifyListeners();
    }
  }

  /// 触发原生进程重启，使已下载的 Shorebird 热更新补丁立即生效
  Future<bool> restartToApplyHotPatch() async {
    if (_restarting) return true;
    _restarting = true;
    _errorMessage = '';
    notifyListeners();

    final ok = await NativeBridge.restartApp();
    if (!ok) {
      _restarting = false;
      _errorMessage = '请手动重启应用以生效';
      notifyListeners();
    }
    return ok;
  }

  Future<AppReleaseInfo?> _fetchLatestRelease() async {
    const headers = {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'your-cinema',
    };

    try {
      final resp = await _dio.get<dynamic>(
        '$_apiBaseUrl/repos/$owner/$repo/releases/latest',
        options: Options(headers: headers),
      );
      if (resp.data is Map<String, dynamic>) {
        return AppReleaseInfo.fromGitHubJson(
          resp.data as Map<String, dynamic>,
        );
      }
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 403 || code == 429) {
        final fallback = await _fetchLatestReleaseViaWebRedirect();
        if (fallback != null) return fallback;
      }
      if (code != 404) rethrow;
    }

    // 兜底：若尚无正式 latest 标记，回退读取最新一条非草稿 Release
    final listResp = await _dio.get<dynamic>(
      '$_apiBaseUrl/repos/$owner/$repo/releases',
      queryParameters: const {'per_page': 5},
      options: Options(headers: headers),
    );
    if (listResp.data is List) {
      for (final item in listResp.data as List) {
        if (item is Map<String, dynamic> && item['draft'] != true) {
          final parsed = AppReleaseInfo.fromGitHubJson(item);
          if (parsed != null) return parsed;
        }
      }
    }
    return null;
  }

  /// GitHub API 触发匿名限流（403/429）时，通过网页重定向解析最新 tag（无限流）
  Future<AppReleaseInfo?> _fetchLatestReleaseViaWebRedirect() async {
    if (_apiBaseUrl != 'https://api.github.com') return null;
    try {
      final resp = await _dio.get<dynamic>(
        'https://github.com/$owner/$repo/releases/latest',
        options: Options(
          followRedirects: false,
          validateStatus: (s) => s != null && s >= 200 && s < 400,
          headers: const {'User-Agent': 'your-cinema'},
        ),
      );
      final loc = resp.headers.value('location') ?? '';
      final match = RegExp(r'/releases/tag/([^/?#]+)$').firstMatch(loc.trim());
      if (match == null) return null;
      final tagName = Uri.decodeComponent(match.group(1)!).trim();
      final version = AppReleaseInfo.normalizeVersion(tagName);
      if (version.isEmpty) return null;
      return AppReleaseInfo(
        tagName: tagName,
        version: version,
        title: 'Your Cinema $tagName',
        notes: '',
        htmlUrl: 'https://github.com/$owner/$repo/releases/tag/$tagName',
        publishedAt: '',
        assets: const [],
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> ignoreVersion(String version) async {
    final norm = AppReleaseInfo.normalizeVersion(version);
    _ignoredVersion = norm;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefIgnoredVersionKey, norm);
    } catch (_) {}
    notifyListeners();
  }

  void cancelDownload() {
    _downloadCancelToken?.cancel('user_cancelled');
  }

  Future<({bool ok, String status, String? error})> downloadAndInstall() async {
    final rel = _latestRelease;
    if (rel == null) {
      return (ok: false, status: 'failed', error: '暂无可用更新');
    }

    // 已下载完成（例如刚授权完未知来源安装权限）直接拉起安装，不重复下载
    if (hasReadyInstaller) {
      return _triggerInstall(_downloadedFilePath!);
    }

    final asset = matchedAsset;
    if (asset == null) {
      final opened = await NativeBridge.openUrl(rel.htmlUrl);
      return (
        ok: opened,
        status: opened ? 'opened_browser' : 'failed',
        error: opened ? null : '未找到当前平台安装包',
      );
    }

    if (_downloading) {
      return (ok: false, status: 'busy', error: null);
    }

    _downloading = true;
    _downloadProgress = 0;
    _downloadedBytes = 0;
    _totalBytes = asset.size;
    _waitingInstallPermission = false;
    _errorMessage = '';
    _downloadCancelToken = CancelToken();
    notifyListeners();

    File? partFile;
    try {
      final cacheDir = await getTemporaryDirectory();
      final updatesDir = Directory(p.join(cacheDir.path, 'updates'));
      if (!await updatesDir.exists()) {
        await updatesDir.create(recursive: true);
      }

      // 清理旧版本安装包缓存
      await for (final entity in updatesDir.list()) {
        if (entity is File && p.basename(entity.path) != asset.name) {
          await entity.delete().catchError((_) => entity);
        }
      }

      final targetPath = p.join(updatesDir.path, asset.name);
      partFile = File('$targetPath.part');
      if (await partFile.exists()) {
        await partFile.delete();
      }

      await _dio.download(
        asset.downloadUrl,
        partFile.path,
        cancelToken: _downloadCancelToken,
        options: Options(
          receiveTimeout: const Duration(minutes: 10),
          headers: const {'User-Agent': 'your-cinema'},
        ),
        onReceiveProgress: (received, total) {
          _downloadedBytes = received;
          if (total > 0) _totalBytes = total;
          if (_totalBytes > 0) {
            _downloadProgress = (received / _totalBytes).clamp(0.0, 1.0);
          }
          notifyListeners();
        },
      );

      // 若 Release 附带 SHA256SUMS.txt，安装前先校验完整性
      final checksumAsset = rel.sha256Asset;
      if (checksumAsset != null) {
        final expectedMap = await _fetchSha256Sums(checksumAsset.downloadUrl);
        final expected = expectedMap[asset.name];
        if (expected != null && expected.isNotEmpty) {
          final actual = await _computeFileSha256(partFile);
          if (actual != expected) {
            await partFile.delete().catchError((_) => partFile!);
            _errorMessage = '安装包校验失败，请重试';
            return (ok: false, status: 'checksum_failed', error: _errorMessage);
          }
        }
      }

      final finalFile = File(targetPath);
      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await partFile.rename(targetPath);

      _downloadedFilePath = targetPath;
      _downloadedVersion = rel.version;
      _downloadProgress = 1.0;
      _downloading = false;
      notifyListeners();

      return await _triggerInstall(targetPath);
    } on DioException catch (e) {
      if (partFile != null && await partFile.exists()) {
        await partFile.delete().catchError((_) => partFile!);
      }
      if (CancelToken.isCancel(e)) {
        return (ok: false, status: 'cancelled', error: null);
      }
      _errorMessage = '下载失败，请检查网络或前往发布页下载';
      return (ok: false, status: 'failed', error: _errorMessage);
    } catch (_) {
      if (partFile != null && await partFile.exists()) {
        await partFile.delete().catchError((_) => partFile!);
      }
      _errorMessage = '下载失败，请稍后重试';
      return (ok: false, status: 'failed', error: _errorMessage);
    } finally {
      _downloading = false;
      _downloadCancelToken = null;
      notifyListeners();
    }
  }

  Future<({bool ok, String status, String? error})> _triggerInstall(
    String filePath,
  ) async {
    final res = await NativeBridge.installUpdatePackage(filePath);
    if (res == 'need_permission') {
      _waitingInstallPermission = true;
      _errorMessage = '允许安装未知应用后，点击继续安装';
      notifyListeners();
      return (ok: false, status: res, error: _errorMessage);
    }
    if (res == 'restarting') {
      _waitingInstallPermission = false;
      _restarting = true;
      _errorMessage = '';
      notifyListeners();
      return (ok: true, status: res, error: null);
    }
    if (res == 'started') {
      _waitingInstallPermission = false;
      _restarting = false;
      _errorMessage = '';
      notifyListeners();
      return (ok: true, status: res, error: null);
    }
    _errorMessage = '无法拉起安装器，请前往发布页手动安装';
    notifyListeners();
    return (ok: false, status: 'failed', error: _errorMessage);
  }

  Future<Map<String, String>> _fetchSha256Sums(String url) async {
    try {
      final resp = await _dio.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 10),
          headers: const {'User-Agent': 'your-cinema'},
        ),
      );
      return AppReleaseInfo.parseSha256Sums(resp.data ?? '');
    } catch (_) {
      return const {};
    }
  }

  Future<String> _computeFileSha256(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase();
  }

  @override
  void dispose() {
    _startupHotPatchTimer?.cancel();
    _startupTimer?.cancel();
    _hotPatchPollTimer?.cancel();
    _hotPatchRetryTimer?.cancel();
    _downloadCancelToken?.cancel();
    if (_ownsDio) {
      _dio.close(force: true);
    }
    _autoPromptController.close();
    _hotPatchReadyController.close();
    super.dispose();
  }
}
