import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../core/platform/native_bridge.dart';
import '../data/db/app_database.dart';
import '../data/models/chart_models.dart';
import '../data/models/media_models.dart';
import '../data/models/source_models.dart';
import '../data/models/video_models.dart';
import 'download_manager.dart';
import 'maccms_client.dart';
import 'search_engine.dart';

enum FollowingLabelTone {
  /// 正在追更连载中
  active,

  /// 待上映 / 待上线（等待正片或片源）
  pending,

  /// 已暂停 / 已完结 / 已上线
  neutral,
}

/// 追片列表卡片的统一状态标签与说明文案
class FollowingLabelState {
  const FollowingLabelState({
    required this.statusLabel,
    required this.tone,
    required this.metaParts,
    required this.isActive,
  });

  final String statusLabel;
  final FollowingLabelTone tone;
  final List<String> metaParts;
  final bool isActive;

  String get metaText => metaParts.join('  ');

  static FollowingLabelState fromRule(
    SeriesAutoDownloadRule sub, {
    DownloadVideoGroup? downloadGroup,
  }) {
    final isTrailerOnly = sub.isTrailerOnly;
    final isPendingSource = sub.isPendingSource;
    final isCompleted = sub.isEffectivelyCompleted;
    final isActive = sub.enabled && !isCompleted;

    final latestRealTitle = sub.latestRealEpisodeTitle;
    final cleanLatestEp =
        DownloadManager.cleanDisplayEpisodeName(latestRealTitle);
    final cleanRemarks =
        SeriesAutoDownloadRule.cleanDisplayRemarks(sub.remarks);
    final realCount = sub.realEpisodeCount;

    final hasFullSeriesRemarks =
        SeriesAutoDownloadRule.isCompletedRemarks(sub.remarks) &&
            (RegExp(r'(?:全|共)\s*\d+\s*[集话期話]').hasMatch(sub.remarks) ||
                sub.remarks.contains('完结') ||
                sub.remarks.contains('全集'));
    final isSingleMovie = !isPendingSource &&
        !isTrailerOnly &&
        realCount <= 1 &&
        cleanLatestEp.isEmpty &&
        !hasFullSeriesRemarks &&
        !SeriesAutoDownloadRule.isOngoingSeries(
          remarks: sub.remarks,
          episodeCount: realCount,
        );

    final String statusLabel;
    final FollowingLabelTone tone;
    if (!sub.enabled) {
      statusLabel = '已暂停';
      tone = FollowingLabelTone.neutral;
    } else if (isTrailerOnly) {
      statusLabel = '待上映';
      tone = FollowingLabelTone.pending;
    } else if (isPendingSource) {
      statusLabel = '待上线';
      tone = FollowingLabelTone.pending;
    } else if (isCompleted) {
      statusLabel = isSingleMovie ? '已上线' : '已完结';
      tone = FollowingLabelTone.neutral;
    } else {
      statusLabel = '追片中';
      tone = FollowingLabelTone.active;
    }

    String downloadPart = '';
    if (downloadGroup != null) {
      final hasDownloading = downloadGroup.tasks.any(
        (t) => t.status == DownloadStatus.downloading,
      );
      if (downloadGroup.hasRunning) {
        if (downloadGroup.hasRetrying && !hasDownloading) {
          downloadPart = '下载重试中';
        } else if (isSingleMovie && downloadGroup.totalCount == 1) {
          downloadPart = '下载中';
        } else if (downloadGroup.completedCount > 0) {
          downloadPart =
              '下载中 ${downloadGroup.completedCount}/${downloadGroup.totalCount} 集';
        } else {
          downloadPart = '下载中';
        }
      } else if (downloadGroup.completedCount > 0 &&
          !downloadGroup.hasPausedOrFailed) {
        if (isSingleMovie && downloadGroup.totalCount == 1) {
          downloadPart = '已下载';
        } else {
          downloadPart = '已下 ${downloadGroup.completedCount} 集';
        }
      } else if (downloadGroup.hasPausedOrFailed) {
        downloadPart = '下载暂停';
      }
    }

    final metaParts = <String>[];
    if (isTrailerOnly) {
      if (!sub.enabled) metaParts.add('待上映');
      final hasTrailerEntry = sub.knownEpisodeTitles.any(
            (t) => t.trim().isNotEmpty,
          ) ||
          sub.lastEpisodeTitle.trim().isNotEmpty;
      metaParts.add(hasTrailerEntry ? '仅预告片' : '暂无正片');
    } else if (isPendingSource) {
      if (!sub.enabled) metaParts.add('待上线');
      metaParts.add('等待片源');
    } else if (isSingleMovie) {
      if (downloadPart.isEmpty) {
        metaParts.add('正片可用');
      }
    } else if (isCompleted) {
      if (RegExp(r'(?:全|共)\s*\d+\s*[集话期話]').hasMatch(cleanRemarks)) {
        metaParts.add(cleanRemarks);
      } else if (realCount > 0) {
        metaParts.add('共 $realCount 集');
      } else if (cleanLatestEp.isNotEmpty) {
        metaParts.add('最新 $cleanLatestEp');
      } else if (cleanRemarks.isNotEmpty) {
        metaParts.add(cleanRemarks);
      }
    } else {
      if (cleanLatestEp.isNotEmpty) {
        metaParts.add('最新 $cleanLatestEp');
      } else if (cleanRemarks.isNotEmpty) {
        metaParts.add(cleanRemarks);
      } else if (realCount > 0) {
        metaParts.add('共 $realCount 集');
      }
    }

    if (sub.sourceName.trim().isNotEmpty) {
      metaParts.add(sub.sourceName.trim());
    }
    if (downloadPart.isNotEmpty) {
      metaParts.add(downloadPart);
    }

    return FollowingLabelState(
      statusLabel: statusLabel,
      tone: tone,
      metaParts: metaParts,
      isActive: isActive,
    );
  }
}

class SeriesUpdateNotice {
  const SeriesUpdateNotice({
    required this.groupKey,
    required this.videoTitle,
    required this.newEpisodeTitles,
  });

  final String groupKey;
  final String videoTitle;
  final List<String> newEpisodeTitles;

  String get message {
    if (newEpisodeTitles.length == 1) {
      final cleanEp = DownloadManager.cleanDisplayEpisodeName(
        newEpisodeTitles.first,
      );
      if (cleanEp.isNotEmpty) {
        return '$videoTitle 更新 $cleanEp，已开始自动下载';
      }
      return '$videoTitle 已上线，已开始自动下载';
    }
    return '$videoTitle 新增 ${newEpisodeTitles.length} 集（至 ${newEpisodeTitles.last}），已开始自动下载';
  }
}

/// 连载剧集追更自动下载服务：
/// - 启动应用时、从后台切回前台时自动检测订阅剧集是否有新集；
/// - 应用在后台或前台运行期间按固定间隔静默轮询；
/// - 检测到最新集后自动加入 `DownloadManager` 下载队列（自动去广告 + 预载弹幕评论），
///   并同时发送系统通知与应用内提示。
class SeriesAutoDownloadService extends ChangeNotifier {
  SeriesAutoDownloadService({
    required this.downloadManager,
    AppDatabase? db,
    MacCmsClient? client,
    MultiSourceSearchEngine? searchEngine,
    this.pollInterval = const Duration(minutes: 15),
    this.resumeCooldown = const Duration(minutes: 3),
    Future<bool> Function({
      required int id,
      required String title,
      required String body,
    })? notifySender,
  })  : _db = db ?? AppDatabase.instance,
        _client = client ?? MacCmsClient(),
        _searchEngine = searchEngine ?? MultiSourceSearchEngine(db: db),
        _notifySender = notifySender ?? NativeBridge.showLocalNotification;

  final DownloadManager downloadManager;
  final AppDatabase _db;
  final MacCmsClient _client;
  final MultiSourceSearchEngine _searchEngine;
  final Duration pollInterval;
  final Duration resumeCooldown;
  final Future<bool> Function({
    required int id,
    required String title,
    required String body,
  }) _notifySender;

  final Map<String, SeriesAutoDownloadRule> _rules = {};
  final Set<String> _notifiedSignatures = {};
  final StreamController<SeriesUpdateNotice> _noticeController =
      StreamController<SeriesUpdateNotice>.broadcast();

  Timer? _pollTimer;
  Timer? _startupTimer;
  CancelToken? _activeCancelToken;
  bool _initialized = false;
  bool _isChecking = false;
  int _checkDone = 0;
  int _checkTotal = 0;
  int _lastCheckAtMs = 0;

  bool get initialized => _initialized;
  bool get isChecking => _isChecking;
  int get checkDone => _checkDone;
  int get checkTotal => _checkTotal;
  double? get checkProgress =>
      _checkTotal > 0 ? (_checkDone / _checkTotal).clamp(0.0, 1.0) : null;
  int get lastCheckAtMs => _lastCheckAtMs;
  Stream<SeriesUpdateNotice> get notices => _noticeController.stream;

  List<SeriesAutoDownloadRule> get subscriptions => _rules.values.toList()
    ..sort((a, b) {
      final aActive = a.enabled && !a.isEffectivelyCompleted ? 0 : 1;
      final bActive = b.enabled && !b.isEffectivelyCompleted ? 0 : 1;
      if (aActive != bActive) return aActive.compareTo(bActive);
      return b.lastUpdatedAt.compareTo(a.lastUpdatedAt);
    });

  /// 所有已开启追片的影片均持续检测（包括标记已完结的视频，避免漏掉后续补档或新资源）
  List<SeriesAutoDownloadRule> get activeSubscriptions =>
      _rules.values.where((r) => r.enabled).toList();

  SeriesAutoDownloadRule? ruleForGroup(String groupKey) => _rules[groupKey];

  bool isActiveForGroup(String groupKey) {
    final r = _rules[groupKey];
    return r != null && r.enabled;
  }

  Future<void> init({bool scheduleStartupCheck = true}) async {
    final list = await _db.getSeriesSubscriptions();
    _rules.clear();
    for (final raw in list) {
      // 自愈历史数据：仅预告片的影片绝不应处于已完结态，恢复为待上映继续追踪正片上线
      if (raw.isTrailerOnly && raw.completed) {
        final healed = await _db.upsertSeriesSubscription(
          raw.copyWith(completed: false),
        );
        _rules[healed.groupKey] = healed;
      } else {
        _rules[raw.groupKey] = raw;
      }
    }
    _initialized = true;
    notifyListeners();
    _syncPollTimer();

    if (scheduleStartupCheck && activeSubscriptions.isNotEmpty) {
      _startupTimer?.cancel();
      _startupTimer = Timer(const Duration(seconds: 3), () {
        unawaited(checkAllNow(reason: 'startup'));
      });
    }
  }

  /// 应用切回前台时自动检测更新（带冷却节流，避免频繁切屏重复请求）
  Future<void> onAppResumed() async {
    if (activeSubscriptions.isEmpty || _isChecking) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastCheckAtMs < resumeCooldown.inMilliseconds) return;
    await checkAllNow(reason: 'resume');
  }

  void _syncPollTimer() {
    if (activeSubscriptions.isEmpty) {
      _pollTimer?.cancel();
      _pollTimer = null;
      return;
    }
    _pollTimer ??= Timer.periodic(pollInterval, (_) {
      unawaited(checkAllNow(reason: 'background'));
    });
  }

  /// 订阅连载剧集或待上线影片自动下载（无片源时传 `sourceLine: null`，上线后自动匹配最快源并下载）
  Future<({SeriesAutoDownloadRule? rule, String? blockedBySource})> subscribe({
    required VideoItem video,
    VideoSourceLine? sourceLine,
  }) async {
    final cleanSource = (sourceLine?.sourceName ?? '').trim();
    final locked = downloadManager.lockedSourceForVideo(
      videoId: video.id,
      videoTitle: video.title,
    );
    if (locked != null && cleanSource.isNotEmpty && locked != cleanSource) {
      return (rule: null, blockedBySource: locked);
    }

    // 首次开启追片时请求系统通知权限
    unawaited(NativeBridge.requestNotificationPermission());

    final groupKey = DownloadManager.buildVideoGroupKey(
      videoTitle: video.title,
      videoId: video.id,
    );
    final eps = sourceLine?.episodes ?? const <EpisodeItem>[];
    var apiUrl = '';
    if (sourceLine != null) {
      try {
        final allSources = await _db.getCollectSources();
        for (final s in allSources) {
          if ((sourceLine.sourceId != null && s.id == sourceLine.sourceId) ||
              s.name.trim() == cleanSource) {
            apiUrl = s.apiUrl;
            break;
          }
        }
      } catch (_) {}
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final existing = _rules[groupKey];
    final knownTitles = <String>[
      for (final e in eps) e.title.trim(),
    ];
    final onlyTrailer = sourceLine != null &&
        SeriesAutoDownloadRule.isTrailerOnlyEpisodes(
          eps,
          remarks: video.remarks,
        );
    final realEps = onlyTrailer
        ? const <EpisodeItem>[]
        : SeriesAutoDownloadRule.filterNonTrailerEpisodes(
            eps,
            remarks: video.remarks,
          );
    final displayLastCount = onlyTrailer ? eps.length : realEps.length;
    final displayLastTitle = onlyTrailer
        ? (eps.isNotEmpty ? eps.last.title : '')
        : (realEps.isNotEmpty
            ? realEps.last.title
            : (eps.isNotEmpty ? eps.last.title : ''));

    final rule = SeriesAutoDownloadRule(
      id: existing?.id,
      groupKey: groupKey,
      videoId: video.id ?? existing?.videoId,
      videoTitle: video.title,
      coverUrl: video.coverUrl.isNotEmpty
          ? video.coverUrl
          : (existing?.coverUrl ?? ''),
      sourceName: sourceLine != null
          ? (cleanSource.isNotEmpty ? cleanSource : sourceLine.sourceName)
          : '',
      playFrom: sourceLine?.playFrom ?? '',
      sourceApiUrl:
          sourceLine != null ? (apiUrl.isNotEmpty ? apiUrl : (existing?.sourceApiUrl ?? '')) : '',
      remoteVodId: sourceLine != null && sourceLine.remoteVodId.isNotEmpty
          ? sourceLine.remoteVodId
          : (sourceLine != null ? (existing?.remoteVodId ?? '') : ''),
      lastEpisodeCount: displayLastCount,
      lastEpisodeTitle: displayLastTitle,
      knownEpisodeTitles: knownTitles,
      remarks: video.remarks.isNotEmpty
          ? video.remarks
          : (sourceLine == null ? '待上线' : (onlyTrailer ? '待上映' : '')),
      enabled: true,
      completed: sourceLine != null &&
          !onlyTrailer &&
          SeriesAutoDownloadRule.isCompletedRemarks(video.remarks),
      lastCheckedAt: now,
      lastUpdatedAt: now,
      createdAt: existing?.createdAt ?? now,
    );

    final saved = await _db.upsertSeriesSubscription(rule);
    _rules[saved.groupKey] = saved;
    notifyListeners();
    _syncPollTimer();
    return (rule: saved, blockedBySource: null);
  }

  Future<void> setEnabled(String groupKey, bool enabled) async {
    final existing = _rules[groupKey];
    if (existing == null) return;
    if (enabled) {
      unawaited(NativeBridge.requestNotificationPermission());
    }
    final next = existing.copyWith(
      enabled: enabled,
      completed: enabled ? false : existing.completed,
      lastUpdatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final saved = await _db.upsertSeriesSubscription(next);
    _rules[groupKey] = saved;
    notifyListeners();
    _syncPollTimer();
  }

  Future<void> unsubscribe(String groupKey) async {
    _rules.remove(groupKey);
    await _db.deleteSeriesSubscription(groupKey);
    notifyListeners();
    _syncPollTimer();
  }

  /// 检测全部已启用的追更剧集，发现新集自动入列下载并发送系统通知
  Future<int> checkAllNow({String reason = 'manual'}) async {
    if (_isChecking) return 0;
    final targets = activeSubscriptions;
    if (targets.isEmpty) return 0;

    _isChecking = true;
    _checkDone = 0;
    _checkTotal = targets.length;
    notifyListeners();
    _activeCancelToken?.cancel();
    final token = CancelToken();
    _activeCancelToken = token;

    var totalNewEpisodes = 0;
    try {
      final allSources = await _db.getCollectSources();
      final byName = <String, CollectSource>{
        for (final s in allSources) s.name.trim(): s,
      };
      final byUrl = <String, CollectSource>{
        for (final s in allSources) s.apiUrl.trim(): s,
      };

      var nextIdx = 0;
      Future<void> worker() async {
        while (!token.isCancelled) {
          final i = nextIdx++;
          if (i >= targets.length) break;
          final rule = targets[i];
          try {
            final added = await _checkSingleRule(
              rule,
              byName: byName,
              byUrl: byUrl,
              cancelToken: token,
            );
            totalNewEpisodes += added;
          } catch (_) {
          } finally {
            _checkDone++;
            notifyListeners();
          }
        }
      }

      final concurrency = targets.length < 2 ? 1 : 2;
      await Future.wait(List.generate(concurrency, (_) => worker()));
      _lastCheckAtMs = DateTime.now().millisecondsSinceEpoch;
    } finally {
      _isChecking = false;
      _checkDone = 0;
      _checkTotal = 0;
      notifyListeners();
      _syncPollTimer();
    }
    return totalNewEpisodes;
  }

  Future<int> _checkSingleRule(
    SeriesAutoDownloadRule rule, {
    required Map<String, CollectSource> byName,
    required Map<String, CollectSource> byUrl,
    required CancelToken cancelToken,
  }) async {
    // 暂无片源的待上线追片：全源严格匹配（含年份/主创校验），上线后锁定最快源并自动下载
    if (rule.sourceName.trim().isEmpty && rule.sourceApiUrl.trim().isEmpty) {
      return _checkPendingWithoutSource(
        rule,
        byName: byName,
        cancelToken: cancelToken,
      );
    }

    CollectSource? source = byUrl[rule.sourceApiUrl.trim()] ??
        byName[rule.sourceName.trim()];
    if (source == null && rule.sourceApiUrl.trim().isNotEmpty) {
      source = CollectSource(
        name: rule.sourceName,
        apiUrl: rule.sourceApiUrl,
        createdAt: rule.createdAt,
      );
    }
    if (source == null) return 0;

    MacCmsVodRecord? matched;
    // 优先按远端 vod_id 精确查询单条，速度极快
    if (rule.remoteVodId.trim().isNotEmpty) {
      try {
        final page = await _client.fetchPage(
          source,
          ids: rule.remoteVodId.trim(),
          cancelToken: cancelToken,
        );
        if (page.records.isNotEmpty) {
          matched = _pickMatchingRecord(page.records, rule.videoTitle);
        }
      } catch (_) {}
    }

    // 回退按片名查询该同一源站
    if (matched == null) {
      final page = await _client.fetchPage(
        source,
        keyword: rule.videoTitle,
        cancelToken: cancelToken,
      );
      matched = _pickMatchingRecord(page.records, rule.videoTitle);
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    if (matched == null) {
      if (rule.isTrailerOnly) {
        return _checkPendingWithoutSource(
          rule,
          byName: byName,
          cancelToken: cancelToken,
        );
      }
      final touched = rule.copyWith(lastCheckedAt: now);
      _rules[rule.groupKey] = await _db.upsertSeriesSubscription(touched);
      return 0;
    }

    final line = _pickMatchingLine(matched.lines, rule);
    if (line == null) return 0;

    final latestEpisodes = line.episodes;
    final stillTrailerOnly = SeriesAutoDownloadRule.isTrailerOnlyEpisodes(
      latestEpisodes,
      remarks: matched.video.remarks,
    );
    if (stillTrailerOnly) {
      // 当前锁定源仍仅有预告片时，继续全源扫描是否有其他源站已出正片
      return _checkPendingWithoutSource(
        rule,
        byName: byName,
        cancelToken: cancelToken,
      );
    }

    final wasTrailerOnly = rule.isTrailerOnly;
    final realLatestEpisodes = SeriesAutoDownloadRule.filterNonTrailerEpisodes(
      latestEpisodes,
      remarks: matched.video.remarks,
    );
    final newEpisodes = SeriesAutoDownloadRule.detectNewEpisodes(
      latestEpisodes: realLatestEpisodes,
      knownTitles: rule.knownEpisodeTitles,
      lastEpisodeCount: rule.lastEpisodeCount,
    );

    final nextRemarks = matched.video.remarks.isNotEmpty
        ? matched.video.remarks
        : rule.remarks;
    final nowCompleted = wasTrailerOnly
        ? !SeriesAutoDownloadRule.isOngoingSeries(
            remarks: nextRemarks,
            typeName: matched.video.typeName,
            episodeCount: realLatestEpisodes.length,
          )
        : SeriesAutoDownloadRule.isCompletedRemarks(nextRemarks);

    if (newEpisodes.isEmpty) {
      final unchanged = rule.copyWith(
        remarks: nextRemarks,
        completed: nowCompleted,
        lastCheckedAt: now,
        remoteVodId: line.remoteVodId.isNotEmpty
            ? line.remoteVodId
            : rule.remoteVodId,
      );
      _rules[rule.groupKey] = await _db.upsertSeriesSubscription(unchanged);
      return 0;
    }

    // 静默刷新本地视频记录的剧集列表（严格保持原有 inLibrary 状态）
    var videoId = rule.videoId;
    try {
      final existingVideo = videoId != null
          ? await _db.getVideoById(videoId)
          : await _db.findVideoByTitleOrDouban(title: rule.videoTitle);
      final savedVideo = await _db.upsertVideoWithSources(
        matched.video,
        matched.lines,
        inLibrary: existingVideo?.inLibrary ?? false,
      );
      videoId = savedVideo.id;
    } catch (_) {}

    final queuedTitles = <String>[];
    for (var i = 0; i < newEpisodes.length; i++) {
      final ep = newEpisodes[i];
      final res = await downloadManager.enqueue(
        videoId: videoId,
        videoTitle: rule.videoTitle,
        coverUrl: matched.video.coverUrl.isNotEmpty
            ? matched.video.coverUrl
            : rule.coverUrl,
        episodeTitle: ep.title,
        sourceName: rule.sourceName,
        sourceUrl: ep.url,
        startImmediately: i == 0,
      );
      // 仅对真正新入列的集数发送更新通知，已在下载列表的不再重复提醒
      if (res.accepted && !res.alreadyExists) {
        queuedTitles.add(ep.title);
      }
    }

    final mergedKnown = <String>{
      ...rule.knownEpisodeTitles,
      ...latestEpisodes.map((e) => e.title.trim()),
    }.toList();

    final updated = rule.copyWith(
      videoId: videoId,
      coverUrl: matched.video.coverUrl.isNotEmpty
          ? matched.video.coverUrl
          : rule.coverUrl,
      remoteVodId:
          line.remoteVodId.isNotEmpty ? line.remoteVodId : rule.remoteVodId,
      lastEpisodeCount: realLatestEpisodes.length,
      lastEpisodeTitle: realLatestEpisodes.isNotEmpty
          ? realLatestEpisodes.last.title
          : latestEpisodes.last.title,
      knownEpisodeTitles: mergedKnown,
      remarks: nextRemarks,
      completed: nowCompleted,
      lastCheckedAt: now,
      lastUpdatedAt: now,
    );
    _rules[rule.groupKey] = await _db.upsertSeriesSubscription(updated);
    notifyListeners();

    if (queuedTitles.isNotEmpty) {
      final sig = buildNotificationSignature(rule.groupKey, queuedTitles);
      if (_notifiedSignatures.add(sig)) {
        final notice = SeriesUpdateNotice(
          groupKey: rule.groupKey,
          videoTitle: rule.videoTitle,
          newEpisodeTitles: queuedTitles,
        );
        if (!_noticeController.isClosed) {
          _noticeController.add(notice);
        }
        final cleanSingle = queuedTitles.length == 1
            ? DownloadManager.cleanDisplayEpisodeName(queuedTitles.first)
            : '';
        final notifTitle = wasTrailerOnly && cleanSingle.isEmpty
            ? '${rule.videoTitle} 已上线'
            : '${rule.videoTitle} 更新了';
        final notifBody = queuedTitles.length == 1
            ? (cleanSingle.isNotEmpty
                ? '$cleanSingle 已开始自动下载'
                : '正片已上线，已开始自动下载')
            : '新增 ${queuedTitles.length} 集（至 ${queuedTitles.last}），已开始自动下载';
        unawaited(
          _notifySender(
            id: rule.groupKey.hashCode.abs() % 100000 + 1000,
            title: notifTitle,
            body: notifBody,
          ),
        );
      }
    }

    return queuedTitles.length;
  }

  /// 检查「暂无片源」或「仅预告片」的追片：严格身份匹配，命中正片后自动测速锁定最快源并入列下载
  Future<int> _checkPendingWithoutSource(
    SeriesAutoDownloadRule rule, {
    required Map<String, CollectSource> byName,
    required CancelToken cancelToken,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    VideoItem? stored;
    try {
      if (rule.videoId != null) {
        stored = await _db.getVideoById(rule.videoId!);
      }
      stored ??= await _db.findVideoByTitleOrDouban(title: rule.videoTitle);
    } catch (_) {}

    final entry = ChartEntry(
      chartKey: '',
      rank: 0,
      doubanId: stored?.doubanId ?? '',
      title: rule.videoTitle,
      coverUrl: stored?.coverUrl.isNotEmpty == true
          ? stored!.coverUrl
          : rule.coverUrl,
      score: stored?.score ?? '',
      year: stored?.year ?? '',
      releaseDate: stored?.releaseDate ?? '',
      region: stored?.area ?? '',
      genres: stored?.typeName ?? '',
      director: stored?.director ?? '',
      actors: stored?.actors ?? '',
      updatedAt: now,
    );

    final matched = await _searchEngine.resolvePlayableForChartEntry(
      entry,
      cancelToken: cancelToken,
      autoSave: false,
      autoSpeedTest: true,
      stopOnExpectedSpeed: true,
    );

    if (matched == null || matched.sources.isEmpty) {
      final touched = rule.copyWith(lastCheckedAt: now);
      _rules[rule.groupKey] = await _db.upsertSeriesSubscription(touched);
      return 0;
    }

    final nonTrailerLines = matched.sources
        .where(
          (l) => !SeriesAutoDownloadRule.isTrailerOnlyEpisodes(
            l.episodes,
            remarks: matched.remarks,
          ),
        )
        .toList();
    final bestLine = nonTrailerLines.isNotEmpty
        ? nonTrailerLines.first
        : matched.sources.first;
    final eps = bestLine.episodes;
    if (eps.isEmpty) {
      final touched = rule.copyWith(lastCheckedAt: now);
      _rules[rule.groupKey] = await _db.upsertSeriesSubscription(touched);
      return 0;
    }

    var videoId = stored?.id ?? rule.videoId;
    try {
      final saved = await _db.upsertVideoWithSources(
        matched,
        matched.sources,
        inLibrary: stored?.inLibrary ?? false,
      );
      videoId = saved.id;
    } catch (_) {}

    return upgradePendingSource(
      video: matched.copyWith(id: videoId),
      bestLine: bestLine,
      existingRule: rule,
      sourcesByName: byName,
    );
  }

  /// 将「待上线 / 待上映」追片升级为已锁定最快片源，并自动入列下载 + 发送去重通知
  Future<int> upgradePendingSource({
    required VideoItem video,
    required VideoSourceLine bestLine,
    SeriesAutoDownloadRule? existingRule,
    Map<String, CollectSource>? sourcesByName,
  }) async {
    final eps = bestLine.episodes;
    if (eps.isEmpty) return 0;

    final groupKey = existingRule?.groupKey ??
        DownloadManager.buildVideoGroupKey(
          videoTitle: video.title,
          videoId: video.id,
        );
    final rule = existingRule ?? _rules[groupKey];
    if (rule == null) return 0;

    final now = DateTime.now().millisecondsSinceEpoch;
    final videoId = video.id ?? rule.videoId;
    var srcApiUrl = sourcesByName?[bestLine.sourceName.trim()]?.apiUrl ?? '';
    if (srcApiUrl.isEmpty) {
      try {
        final allSources = await _db.getCollectSources();
        for (final s in allSources) {
          if ((bestLine.sourceId != null && s.id == bestLine.sourceId) ||
              s.name.trim() == bestLine.sourceName.trim()) {
            srcApiUrl = s.apiUrl;
            break;
          }
        }
      } catch (_) {}
    }

    // 仅预告片时不自动下载预告片、不标完结，保持「待上映」继续等待正片上线
    if (SeriesAutoDownloadRule.isTrailerOnlyEpisodes(
      eps,
      remarks: video.remarks,
    )) {
      final updated = rule.copyWith(
        videoId: videoId,
        coverUrl: video.coverUrl.isNotEmpty ? video.coverUrl : rule.coverUrl,
        sourceName: bestLine.sourceName,
        playFrom: bestLine.playFrom,
        sourceApiUrl: srcApiUrl.isNotEmpty ? srcApiUrl : rule.sourceApiUrl,
        remoteVodId: bestLine.remoteVodId,
        lastEpisodeCount: eps.length,
        lastEpisodeTitle: eps.last.title,
        knownEpisodeTitles: [for (final e in eps) e.title.trim()],
        remarks: video.remarks.isNotEmpty ? video.remarks : '待上映',
        completed: false,
        lastCheckedAt: now,
        lastUpdatedAt: rule.isTrailerOnly ? rule.lastUpdatedAt : now,
      );
      _rules[rule.groupKey] = await _db.upsertSeriesSubscription(updated);
      notifyListeners();
      _syncPollTimer();
      return 0;
    }

    final realEps = SeriesAutoDownloadRule.filterNonTrailerEpisodes(
      eps,
      remarks: video.remarks,
    );
    if (realEps.isEmpty) return 0;

    if (videoId != null) {
      unawaited(
        _db.markPlatformSyncItemsReadyByTitle(
          title: rule.videoTitle,
          videoId: videoId,
          sourceName: bestLine.sourceName,
          latencyMs: bestLine.speedLatencyMs,
          speedKbps: bestLine.speedKbps,
        ),
      );
    }

    final queuedTitles = <String>[];
    for (var i = 0; i < realEps.length; i++) {
      final ep = realEps[i];
      final res = await downloadManager.enqueue(
        videoId: videoId,
        videoTitle: rule.videoTitle,
        coverUrl: video.coverUrl.isNotEmpty ? video.coverUrl : rule.coverUrl,
        episodeTitle: ep.title,
        sourceName: bestLine.sourceName,
        sourceUrl: ep.url,
        startImmediately: i == 0,
      );
      if (res.accepted && !res.alreadyExists) {
        queuedTitles.add(ep.title);
      }
    }

    final nextRemarks = video.remarks;
    final isStillOngoing = SeriesAutoDownloadRule.isOngoingSeries(
      remarks: nextRemarks,
      typeName: video.typeName,
      episodeCount: realEps.length,
    );

    final updated = rule.copyWith(
      videoId: videoId,
      coverUrl: video.coverUrl.isNotEmpty ? video.coverUrl : rule.coverUrl,
      sourceName: bestLine.sourceName,
      playFrom: bestLine.playFrom,
      sourceApiUrl: srcApiUrl,
      remoteVodId: bestLine.remoteVodId,
      lastEpisodeCount: realEps.length,
      lastEpisodeTitle: realEps.last.title,
      knownEpisodeTitles: [for (final e in eps) e.title.trim()],
      remarks: nextRemarks,
      // 若是单部电影或已完结剧集，首次上线下载完即标记完结；连载剧集继续追踪后续更新
      completed: !isStillOngoing,
      lastCheckedAt: now,
      lastUpdatedAt: now,
    );
    _rules[rule.groupKey] = await _db.upsertSeriesSubscription(updated);
    notifyListeners();
    _syncPollTimer();

    if (queuedTitles.isNotEmpty) {
      final sig = buildNotificationSignature(rule.groupKey, queuedTitles);
      if (_notifiedSignatures.add(sig)) {
        final notice = SeriesUpdateNotice(
          groupKey: rule.groupKey,
          videoTitle: rule.videoTitle,
          newEpisodeTitles: queuedTitles,
        );
        if (!_noticeController.isClosed) {
          _noticeController.add(notice);
        }
        final cleanSingle = queuedTitles.length == 1
            ? DownloadManager.cleanDisplayEpisodeName(queuedTitles.first)
            : '';
        final body = queuedTitles.length == 1
            ? (cleanSingle.isNotEmpty
                ? '$cleanSingle 已开始自动下载'
                : '已上线，开始自动下载')
            : '已上线 ${queuedTitles.length} 集（至 ${queuedTitles.last}），开始自动下载';
        unawaited(
          _notifySender(
            id: rule.groupKey.hashCode.abs() % 100000 + 1000,
            title: '${rule.videoTitle} 已上线',
            body: body,
          ),
        );
      }
    }

    return queuedTitles.length;
  }

  /// 生成用于通知去重的稳定签名（归一化前导零集数，如 第03集 与 第3集 视为同一通知）
  static String buildNotificationSignature(
    String groupKey,
    List<String> episodeTitles,
  ) {
    final normalized = episodeTitles
        .map(SeriesAutoDownloadRule.normalizeEpisodeIdentity)
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    return '$groupKey|${normalized.join(',')}';
  }

  static MacCmsVodRecord? _pickMatchingRecord(
    List<MacCmsVodRecord> records,
    String targetTitle,
  ) {
    if (records.isEmpty) return null;
    final targetKey = TextNormalizer.canonicalTitleKey(targetTitle);
    for (final r in records) {
      if (TextNormalizer.canonicalTitleKey(r.video.title) == targetKey) {
        return r;
      }
    }
    for (final r in records) {
      final key = TextNormalizer.canonicalTitleKey(r.video.title);
      if (key.contains(targetKey) || targetKey.contains(key)) {
        return r;
      }
    }
    return records.first;
  }

  static VideoSourceLine? _pickMatchingLine(
    List<VideoSourceLine> lines,
    SeriesAutoDownloadRule rule,
  ) {
    if (lines.isEmpty) return null;
    if (rule.playFrom.trim().isNotEmpty) {
      for (final l in lines) {
        if (l.playFrom.trim() == rule.playFrom.trim()) return l;
      }
    }
    // 选择剧集最多且优先直连 HLS 的线路
    final sorted = List<VideoSourceLine>.from(lines)
      ..sort((a, b) {
        final aHls = a.episodes.any((e) => e.isHls) ? 0 : 1;
        final bHls = b.episodes.any((e) => e.isHls) ? 0 : 1;
        if (aHls != bHls) return aHls.compareTo(bHls);
        return b.episodes.length.compareTo(a.episodes.length);
      });
    return sorted.first;
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _startupTimer?.cancel();
    _activeCancelToken?.cancel();
    _noticeController.close();
    super.dispose();
  }
}
