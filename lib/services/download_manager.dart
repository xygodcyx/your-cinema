import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/db/app_database.dart';
import '../data/models/ad_filter_models.dart';
import '../data/models/community_models.dart';
import '../data/models/media_models.dart';
import '../data/models/video_models.dart';
import 'community_comment_service.dart';
import 'danmaku_service.dart';
import 'hls_ad_cleaner.dart';

class DownloadEnqueueResult {
  const DownloadEnqueueResult({
    this.task,
    this.blockedBySource,
    this.alreadyExists = false,
  });

  final DownloadTask? task;
  final String? blockedBySource;
  final bool alreadyExists;

  bool get isBlocked => blockedBySource != null;
  bool get accepted => task != null && !isBlocked;
}

class DownloadVideoGroup {
  const DownloadVideoGroup({
    required this.groupKey,
    required this.videoId,
    required this.videoTitle,
    required this.coverUrl,
    required this.sourceName,
    required this.tasks,
  });

  final String groupKey;
  final int? videoId;
  final String videoTitle;
  final String coverUrl;
  final String sourceName;
  final List<DownloadTask> tasks;

  int get totalCount => tasks.length;

  int get completedCount =>
      tasks.where((t) => t.status == DownloadStatus.completed).length;

  bool get isAllCompleted =>
      tasks.isNotEmpty && completedCount == tasks.length;

  bool get hasRunning => tasks.any(
        (t) =>
            t.status == DownloadStatus.downloading ||
            t.status == DownloadStatus.queued,
      );

  bool get hasPausedOrFailed => tasks.any(
        (t) =>
            t.status == DownloadStatus.paused ||
            t.status == DownloadStatus.failed,
      );

  double get overallProgress {
    if (tasks.isEmpty) return 0.0;
    final sum = tasks.fold<double>(
      0.0,
      (acc, t) =>
          acc + (t.status == DownloadStatus.completed ? 1.0 : t.progress),
    );
    return (sum / tasks.length).clamp(0.0, 1.0);
  }

  int get latestUpdatedAt => tasks.fold<int>(
        0,
        (best, t) => t.updatedAt > best ? t.updatedAt : best,
      );

  /// 该影片首次被用户加入下载列表的时间（用于下载页固定排序）
  int get firstAddedAt => tasks.fold<int>(
        tasks.first.createdAt,
        (best, t) => t.createdAt < best ? t.createdAt : best,
      );

  bool get hasRetrying => tasks.any(
        (t) =>
            t.status == DownloadStatus.queued && t.errorMessage == '重试中',
      );
}

class HlsPlaylistParseResult {
  const HlsPlaylistParseResult({
    required this.isMaster,
    required this.bestVariantUrl,
    required this.mediaLines,
    required this.segmentUrls,
    required this.keyUrls,
    required this.mapUrl,
  });

  final bool isMaster;
  final String? bestVariantUrl;
  final List<String> mediaLines;
  final List<String> segmentUrls;
  final Set<String> keyUrls;
  final String? mapUrl;
}

class HlsPlaylistParser {
  static final RegExp _uriAttrRegex = RegExp(r'URI="([^"]+)"');

  static HlsPlaylistParseResult parse(String content, Uri baseUri) {
    final lines = const LineSplitter().convert(content);
    var isMaster = false;
    String? bestVariantUrl;
    var bestBandwidth = -1;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.startsWith('#EXT-X-STREAM-INF')) {
        isMaster = true;
        final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
        final bw = int.tryParse(bwMatch?.group(1) ?? '0') ?? 0;
        for (var j = i + 1; j < lines.length; j++) {
          final next = lines[j].trim();
          if (next.isEmpty || next.startsWith('#')) continue;
          if (bw >= bestBandwidth) {
            bestBandwidth = bw;
            bestVariantUrl = baseUri.resolve(next).toString();
          }
          break;
        }
      }
    }

    if (isMaster) {
      return HlsPlaylistParseResult(
        isMaster: true,
        bestVariantUrl: bestVariantUrl,
        mediaLines: lines,
        segmentUrls: const [],
        keyUrls: const {},
        mapUrl: null,
      );
    }

    final segments = <String>[];
    final keys = <String>{};
    String? mapUrl;

    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-KEY')) {
        final m = _uriAttrRegex.firstMatch(line);
        if (m != null && m.group(1)!.isNotEmpty) {
          keys.add(baseUri.resolve(m.group(1)!).toString());
        }
      } else if (line.startsWith('#EXT-X-MAP')) {
        final m = _uriAttrRegex.firstMatch(line);
        if (m != null && m.group(1)!.isNotEmpty) {
          mapUrl = baseUri.resolve(m.group(1)!).toString();
        }
      } else if (!line.startsWith('#')) {
        segments.add(baseUri.resolve(line).toString());
      }
    }

    return HlsPlaylistParseResult(
      isMaster: false,
      bestVariantUrl: null,
      mediaLines: lines,
      segmentUrls: segments,
      keyUrls: keys,
      mapUrl: mapUrl,
    );
  }

  /// 将远程 m3u8 重写为本地离线可播的 index.m3u8（替换切片/密钥/初始化段路径）
  static String rewriteToLocal({
    required List<String> lines,
    required Uri baseUri,
    required Map<String, String> segmentFileMap,
    required Map<String, String> keyFileMap,
    String? localMapFilename,
  }) {
    final out = StringBuffer();
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-KEY')) {
        final replaced = line.replaceAllMapped(_uriAttrRegex, (m) {
          final abs = baseUri.resolve(m.group(1)!).toString();
          final localName = keyFileMap[abs];
          return localName != null ? 'URI="$localName"' : m.group(0)!;
        });
        out.writeln(replaced);
      } else if (line.startsWith('#EXT-X-MAP') && localMapFilename != null) {
        final replaced = line.replaceAllMapped(
          _uriAttrRegex,
          (_) => 'URI="$localMapFilename"',
        );
        out.writeln(replaced);
      } else if (line.startsWith('#')) {
        out.writeln(line);
      } else {
        final abs = baseUri.resolve(line).toString();
        final localName = segmentFileMap[abs];
        if (localName != null) {
          out.writeln(localName);
        }
      }
    }
    return out.toString();
  }
}

/// 离线下载管理器：
/// - 支持 MP4/MKV 直链 Range 断点续传；
/// - 支持 HLS (.m3u8) 6 线程并发切片下载 + AES-128 密钥离线化 + 本地 m3u8 重写；
/// - 任务状态持久化到 SQLite，支持暂停、恢复、删除及离线播放 / 离线投屏。
class DownloadManager extends ChangeNotifier {
  DownloadManager({
    AppDatabase? db,
    Dio? dio,
    DanmakuService? danmakuService,
    CommunityCommentService? commentService,
  })  : _db = db ?? AppDatabase.instance,
        _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 30),
                headers: const {
                  'User-Agent':
                      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
                },
              ),
            ),
        _danmakuService = danmakuService ?? DanmakuService(db: db),
        _commentService = commentService ?? CommunityCommentService(db: db);

  static const int _hlsWorkers = 6;
  static const int _maxConcurrentTasks = 2;
  static const List<int> retryBackoffSeconds = [3, 8, 15];

  final AppDatabase _db;
  final Dio _dio;
  final DanmakuService _danmakuService;
  final CommunityCommentService _commentService;

  final Map<String, DownloadTask> _tasks = {};
  final Map<String, CancelToken> _tokens = {};
  final Set<String> _runningKeys = {};
  final Map<String, int> _retryAttempts = {};
  final Map<String, Timer> _retryTimers = {};
  final Map<String, int> _queueOrder = {};
  final Map<String, int> _priorityOrder = {};
  int _nextQueueOrder = 0;
  int _nextPriorityOrder = 0;
  final Set<String> _commentsSyncedGroups = {};
  final Set<String> _syncingExtrasGroups = {};
  bool _initialized = false;

  bool get initialized => _initialized;

  bool isSyncingExtras(String groupKey) =>
      _syncingExtrasGroups.contains(groupKey);

  static int computeRetryDelaySeconds(int failedAttemptIndex) {
    final idx = failedAttemptIndex.clamp(0, retryBackoffSeconds.length - 1);
    return retryBackoffSeconds[idx];
  }

  List<DownloadTask> get tasks => _tasks.values.toList()
    ..sort((a, b) {
      final createdCmp = b.createdAt.compareTo(a.createdAt);
      if (createdCmp != 0) return createdCmp;
      return a.taskKey.compareTo(b.taskKey);
    });

  /// 按影片自动合并分组（组内按集数自然升序，组间按首次添加时间倒序）
  List<DownloadVideoGroup> get groupedTasks => groupTasks(_tasks.values);

  static String buildVideoGroupKey({
    required String videoTitle,
    int? videoId,
  }) {
    final norm = TextNormalizer.canonicalTitleKey(videoTitle);
    if (norm.isNotEmpty) return norm;
    if (videoId != null) return 'id:$videoId';
    return videoTitle.trim().toLowerCase();
  }

  static int compareEpisodeOrder(DownloadTask a, DownloadTask b) {
    final numA = _extractFirstNumber(a.episodeTitle);
    final numB = _extractFirstNumber(b.episodeTitle);
    if (numA != null && numB != null && numA != numB) {
      return numA.compareTo(numB);
    }
    if (numA != null && numB == null) return -1;
    if (numA == null && numB != null) return 1;
    final createdCmp = a.createdAt.compareTo(b.createdAt);
    if (createdCmp != 0) return createdCmp;
    return a.episodeTitle.compareTo(b.episodeTitle);
  }

  static int? _extractFirstNumber(String text) {
    final m = RegExp(r'(\d+)').firstMatch(text);
    return m != null ? int.tryParse(m.group(1)!) : null;
  }

  static List<DownloadVideoGroup> groupTasks(Iterable<DownloadTask> allTasks) {
    final byKey = <String, List<DownloadTask>>{};
    for (final t in allTasks) {
      final gk = buildVideoGroupKey(
        videoTitle: t.videoTitle,
        videoId: t.videoId,
      );
      byKey.putIfAbsent(gk, () => []).add(t);
    }

    final groups = <DownloadVideoGroup>[];
    for (final entry in byKey.entries) {
      final list = List<DownloadTask>.from(entry.value)
        ..sort(compareEpisodeOrder);
      final rep = list.first;
      final cover = list
          .firstWhere(
            (t) => t.coverUrl.isNotEmpty,
            orElse: () => rep,
          )
          .coverUrl;
      final vid = list
          .firstWhere(
            (t) => t.videoId != null,
            orElse: () => rep,
          )
          .videoId;
      groups.add(
        DownloadVideoGroup(
          groupKey: entry.key,
          videoId: vid,
          videoTitle: rep.videoTitle,
          coverUrl: cover,
          sourceName: rep.sourceName,
          tasks: list,
        ),
      );
    }

    // 按影片首次加入下载的时间固定排序，后续下载新集或进度刷新都不会改变卡片位置
    groups.sort((a, b) {
      final addedCmp = b.firstAddedAt.compareTo(a.firstAddedAt);
      if (addedCmp != 0) return addedCmp;
      return a.groupKey.compareTo(b.groupKey);
    });
    return groups;
  }

  /// 查询某部影片当前已锁定的下载片源名（若尚未下载返回 null）
  String? lockedSourceForVideo({
    int? videoId,
    required String videoTitle,
  }) {
    final gKey = buildVideoGroupKey(videoTitle: videoTitle, videoId: videoId);
    for (final t in _tasks.values) {
      if (buildVideoGroupKey(videoTitle: t.videoTitle, videoId: t.videoId) ==
              gKey &&
          t.sourceName.trim().isNotEmpty) {
        return t.sourceName.trim();
      }
    }
    return null;
  }

  /// 查询某部影片已在下载列表中的集数名称集合
  Set<String> existingEpisodeTitlesForVideo({
    int? videoId,
    required String videoTitle,
  }) {
    final gKey = buildVideoGroupKey(videoTitle: videoTitle, videoId: videoId);
    return {
      for (final t in _tasks.values)
        if (buildVideoGroupKey(videoTitle: t.videoTitle, videoId: t.videoId) ==
            gKey)
          t.episodeTitle.trim(),
    };
  }

  Future<void> init() async {
    final stored = await _db.getDownloads();
    stored.sort((a, b) {
      final cmp = a.createdAt.compareTo(b.createdAt);
      return cmp != 0 ? cmp : a.taskKey.compareTo(b.taskKey);
    });
    _tasks.clear();
    _queueOrder.clear();
    _priorityOrder.clear();
    _nextQueueOrder = 0;
    _nextPriorityOrder = 0;
    for (final t in stored) {
      // 只有用户手动暂停的才会保持暂停；其余被退出/中断/失败的任务自动继续下载
      if (t.status == DownloadStatus.paused ||
          t.status == DownloadStatus.completed) {
        _tasks[t.taskKey] = t;
        _queueOrder[t.taskKey] = _nextQueueOrder++;
      } else {
        final resumed = t.copyWith(
          status: DownloadStatus.queued,
          errorMessage: '',
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
        _tasks[resumed.taskKey] = resumed;
        _queueOrder[resumed.taskKey] = _nextQueueOrder++;
        unawaited(_db.upsertDownload(resumed));
      }
    }
    _initialized = true;
    notifyListeners();
    _pumpQueue();
  }

  /// 应用从后台回到前台时立即续跑所有未手动暂停的等待任务
  void onAppResumed() {
    if (!_initialized) return;
    for (final entry in _retryTimers.entries.toList()) {
      entry.value.cancel();
      _retryTimers.remove(entry.key);
    }
    _pumpQueue();
  }

  static String buildTaskKey(String url) =>
      sha1.convert(utf8.encode(url)).toString().substring(0, 16);

  static final RegExp _realEpisodeRegex = RegExp(
    r'(第\s*\d+\s*[集话期話部卷]|(?:ep|e)\s*\d+|s\d+e\d+|\d{6,8}期|^[0-9]{1,4}$|上集|下集|中集|番外|特别篇|OVA|OAD)',
    caseSensitive: false,
  );
  static final RegExp _sourceTagCodeRegex = RegExp(
    r'^(tc|ts|hd|bd|cam|hc|scr|dvd|4k|2k|1080p|720p|480p|蓝光|超清|高清|标清|抢先版?|枪版|正片|中字|国语|粤语|英语|未删减|原盘|hd中字|bd中字|tc中字|tc国语|hd国语|bd国语|国语中字|中英双字|双语|m3u8|[a-z]{1,6}\d*)$',
    caseSensitive: false,
  );

  /// 过滤源站画质/版本代号（如 TC、HD中字、BD、正片），仅保留真正的集数名
  static String cleanDisplayEpisodeName(String episodeTitle) {
    final ep = episodeTitle.trim();
    if (ep.isEmpty) return '';
    if (_sourceTagCodeRegex.hasMatch(ep)) return '';
    if (_realEpisodeRegex.hasMatch(ep)) return ep;
    // 若包含常见画质前缀词且不含集/话/期，视为源站版本代号而非集名
    if (RegExp(
      r'(?:tc|ts|hd|bd|cam|4k|1080p|720p|抢先|枪版|蓝光|超清|高清|中字|国语|粤语|未删减|正片)',
      caseSensitive: false,
    ).hasMatch(ep)) {
      return '';
    }
    return ep;
  }

  /// 生成加入下载提示文案：只展示资源名和集名（无源站代号）
  static String formatEnqueuedMessage({
    required String videoTitle,
    required String episodeTitle,
    int addedCount = 1,
    bool alreadyExists = false,
  }) {
    final name = videoTitle.trim();
    if (alreadyExists || addedCount <= 0) {
      return name.isNotEmpty ? '$name 已在下载列表' : '已在下载列表';
    }
    if (addedCount > 1) {
      return '已加入下载 $name ($addedCount 集)';
    }
    final cleanEp = cleanDisplayEpisodeName(episodeTitle);
    if (cleanEp.isNotEmpty) {
      return '已加入下载 $name $cleanEp';
    }
    return '已加入下载 $name';
  }

  Future<Directory> _getDownloadsRoot() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, 'downloads'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<DownloadEnqueueResult> enqueue({
    int? videoId,
    required String videoTitle,
    String coverUrl = '',
    required String episodeTitle,
    required String sourceName,
    required String sourceUrl,
    bool startImmediately = true,
  }) async {
    final cleanSource = sourceName.trim();
    final cleanEp = episodeTitle.trim();
    final gKey = buildVideoGroupKey(videoTitle: videoTitle, videoId: videoId);

    // 同一部影片禁止跨片源重复下载，避免连贯性与完整性受损
    final locked = lockedSourceForVideo(
      videoId: videoId,
      videoTitle: videoTitle,
    );
    if (locked != null && cleanSource.isNotEmpty && locked != cleanSource) {
      return DownloadEnqueueResult(blockedBySource: locked);
    }

    final key = buildTaskKey(sourceUrl);
    final existingByKey = _tasks[key];
    if (existingByKey != null) {
      if (existingByKey.status == DownloadStatus.paused ||
          existingByKey.status == DownloadStatus.failed) {
        await resume(key, startImmediately: startImmediately);
      }
      return DownloadEnqueueResult(task: _tasks[key], alreadyExists: true);
    }

    // 同片源同集去重（避免相同集数因链接变动重复入列）
    for (final t in _tasks.values) {
      if (buildVideoGroupKey(videoTitle: t.videoTitle, videoId: t.videoId) ==
              gKey &&
          t.episodeTitle.trim() == cleanEp) {
        if (t.status == DownloadStatus.paused ||
            t.status == DownloadStatus.failed) {
          await resume(t.taskKey, startImmediately: startImmediately);
        }
        return DownloadEnqueueResult(
          task: _tasks[t.taskKey],
          alreadyExists: true,
        );
      }
    }

    final root = await _getDownloadsRoot();
    final isHls = sourceUrl.toLowerCase().contains('.m3u8');
    final localPath = isHls
        ? p.join(root.path, key, 'index.m3u8')
        : p.join(root.path, '$key.mp4');

    final now = DateTime.now().millisecondsSinceEpoch;
    final task = DownloadTask(
      taskKey: key,
      videoId: videoId,
      videoTitle: videoTitle,
      coverUrl: coverUrl,
      episodeTitle: cleanEp.isNotEmpty ? cleanEp : episodeTitle,
      sourceName: cleanSource.isNotEmpty ? cleanSource : sourceName,
      sourceUrl: sourceUrl,
      mediaFormat: isHls ? 'hls' : 'mp4',
      localPath: localPath,
      status: DownloadStatus.queued,
      createdAt: now,
      updatedAt: now,
    );

    // 同一影片新增集数时仅追加任务，完整保留此前已下载/下载中的集数
    _tasks[key] = task;
    _queueOrder[key] = _nextQueueOrder++;
    await _db.upsertDownload(task);
    notifyListeners();
    if (startImmediately) {
      await _markPriorityAndPump(key);
    } else {
      _pumpQueue();
    }
    // 后台静默附带下载当前集弹幕与影片短评，离线播放同样完整
    unawaited(_prefetchExtrasForTask(task));
    return DownloadEnqueueResult(task: task);
  }

  Future<void> _prefetchExtrasForTask(DownloadTask task) async {
    final gKey = buildVideoGroupKey(
      videoTitle: task.videoTitle,
      videoId: task.videoId,
    );
    var doubanId = '';
    var year = '';
    var subtitle = '';
    var remarks = '';
    List<String> epTitles = const [];
    if (task.videoId != null) {
      try {
        final v = await _db.getVideoById(task.videoId!);
        doubanId = v?.doubanId ?? '';
        year = v?.year ?? '';
        subtitle = v?.subtitle ?? '';
        remarks = v?.remarks ?? '';
        final matchedLine = v?.sources.cast<VideoSourceLine?>().firstWhere(
              (s) => s?.sourceName == task.sourceName,
              orElse: () => v.sources.isNotEmpty ? v.sources.first : null,
            );
        if (matchedLine != null) {
          epTitles = [for (final e in matchedLine.episodes) e.title];
        }
      } catch (_) {}
    }

    // 1. 拉取并保存该集离线弹幕
    unawaited(() async {
      try {
        final epIdx = epTitles.indexOf(task.episodeTitle);
        await _danmakuService.loadMergedDanmaku(
          title: task.videoTitle,
          episodeIndex: epIdx >= 0 ? epIdx : 0,
          episodeTitle: task.episodeTitle,
          doubanId: doubanId,
          year: year,
          subtitle: subtitle,
          remarks: remarks,
          totalEpisodes: epTitles.isNotEmpty ? epTitles.length : null,
          episodeTitles: epTitles,
          useOfflineCache: true,
          saveForOffline: true,
        );
      } catch (_) {}
    }());

    // 2. 同部影片短评每轮仅拉取一次供离线查看
    if (_commentsSyncedGroups.add(gKey)) {
      unawaited(() async {
        try {
          await _commentService.fetchComments(
            title: task.videoTitle,
            doubanId: doubanId,
            useOfflineCache: true,
            saveForOffline: true,
          );
        } catch (_) {}
      }());
    }
  }

  /// 对已下载影片手动补充下载 / 更新全部集数的弹幕与公开短评
  Future<({int danmakuCount, int commentCount, int episodesSynced})>
      syncOfflineExtrasForGroup(
    DownloadVideoGroup group, {
    bool forceRefresh = true,
  }) async {
    if (_syncingExtrasGroups.contains(group.groupKey)) {
      return (danmakuCount: 0, commentCount: 0, episodesSynced: 0);
    }
    _syncingExtrasGroups.add(group.groupKey);
    notifyListeners();

    try {
      var doubanId = '';
      var year = '';
      var subtitle = '';
      var remarks = '';
      if (group.videoId != null) {
        try {
          final v = await _db.getVideoById(group.videoId!);
          doubanId = v?.doubanId ?? '';
          year = v?.year ?? '';
          subtitle = v?.subtitle ?? '';
          remarks = v?.remarks ?? '';
        } catch (_) {}
      }

      final commentsFuture = _commentService
          .fetchComments(
            title: group.videoTitle,
            doubanId: doubanId,
            forceRefresh: forceRefresh,
            saveForOffline: true,
          )
          .catchError((_) => const <PublicComment>[]);

      var totalDanmaku = 0;
      var syncedEps = 0;
      final epList = group.tasks;
      final epTitles = [for (final t in epList) t.episodeTitle];
      var nextIdx = 0;

      Future<void> worker() async {
        while (true) {
          final i = nextIdx++;
          if (i >= epList.length) break;
          final t = epList[i];
          try {
            final bundle = await _danmakuService.loadMergedDanmaku(
              title: t.videoTitle,
              episodeIndex: i,
              episodeTitle: t.episodeTitle,
              doubanId: doubanId,
              year: year,
              subtitle: subtitle,
              remarks: remarks,
              totalEpisodes: epList.length,
              episodeTitles: epTitles,
              forceRefresh: forceRefresh,
              saveForOffline: true,
            );
            totalDanmaku += bundle.totalCount;
            if (bundle.totalCount > 0) syncedEps++;
          } catch (_) {}
        }
      }

      await Future.wait([
        commentsFuture,
        Future.wait(List.generate(epList.length < 2 ? 1 : 2, (_) => worker())),
      ]);
      final comments = await commentsFuture;
      _commentsSyncedGroups.add(group.groupKey);
      return (
        danmakuCount: totalDanmaku,
        commentCount: comments.length,
        episodesSynced: syncedEps,
      );
    } finally {
      _syncingExtrasGroups.remove(group.groupKey);
      notifyListeners();
    }
  }

  Future<void> pauseGroup(String groupKey) async {
    final targets = _tasks.values
        .where(
          (t) =>
              buildVideoGroupKey(
                    videoTitle: t.videoTitle,
                    videoId: t.videoId,
                  ) ==
                  groupKey &&
              (t.status == DownloadStatus.downloading ||
                  t.status == DownloadStatus.queued ||
                  t.status == DownloadStatus.failed),
        )
        .map((t) => t.taskKey)
        .toList();
    for (final k in targets) {
      await pause(k);
    }
  }

  Future<void> resumeGroup(String groupKey) async {
    await startGroupNow(groupKey);
  }

  /// 立即下载指定任务：将任务置顶并立即启动；并发槽位已满时打断最早运行的任务，
  /// 被打断的任务保留进度回到 FIFO 队列等待继续。
  Future<void> startNow(String taskKey) async {
    _retryTimers.remove(taskKey)?.cancel();
    _retryAttempts.remove(taskKey);
    final t = _tasks[taskKey];
    if (t == null || t.status == DownloadStatus.completed) return;
    if (_runningKeys.contains(taskKey)) return;
    final next = t.copyWith(
      status: DownloadStatus.queued,
      errorMessage: '',
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _tasks[taskKey] = next;
    _queueOrder.putIfAbsent(taskKey, () => _nextQueueOrder++);
    await _db.upsertDownload(next);
    notifyListeners();
    await _markPriorityAndPump(taskKey);
  }

  Future<void> prioritizeTask(String taskKey) => startNow(taskKey);

  /// 立即下载整部影片：恢复该组未完成任务并按 FIFO 排队，其中最早一集立即启动。
  Future<void> startGroupNow(String groupKey) async {
    final targets = _tasks.values
        .where(
          (t) =>
              buildVideoGroupKey(
                    videoTitle: t.videoTitle,
                    videoId: t.videoId,
                  ) ==
                  groupKey &&
              t.status != DownloadStatus.completed,
        )
        .toList()
      ..sort(compareEpisodeOrder);
    if (targets.isEmpty) return;

    DownloadTask? immediate;
    for (final item in targets) {
      _retryTimers.remove(item.taskKey)?.cancel();
      _retryAttempts.remove(item.taskKey);
      if (_runningKeys.contains(item.taskKey)) continue;
      final latest = _tasks[item.taskKey] ?? item;
      if (latest.status == DownloadStatus.completed) continue;
      final next = latest.copyWith(
        status: DownloadStatus.queued,
        errorMessage: '',
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      _tasks[item.taskKey] = next;
      _queueOrder.putIfAbsent(item.taskKey, () => _nextQueueOrder++);
      await _db.upsertDownload(next);
      immediate ??= next;
    }
    notifyListeners();
    if (immediate != null) {
      await _markPriorityAndPump(immediate.taskKey);
    } else {
      _pumpQueue();
    }
  }

  Future<void> deleteGroup(String groupKey) async {
    final targets = _tasks.values
        .where(
          (t) =>
              buildVideoGroupKey(
                videoTitle: t.videoTitle,
                videoId: t.videoId,
              ) ==
              groupKey,
        )
        .map((t) => t.taskKey)
        .toList();
    for (final k in targets) {
      await delete(k);
    }
  }

  Future<void> pause(String taskKey) async {
    _retryTimers.remove(taskKey)?.cancel();
    _retryAttempts.remove(taskKey);
    _priorityOrder.remove(taskKey);
    _tokens[taskKey]?.cancel('paused');
    _tokens.remove(taskKey);
    _runningKeys.remove(taskKey);
    final t = _tasks[taskKey];
    if (t == null) return;
    final next = t.copyWith(
      status: DownloadStatus.paused,
      errorMessage: '',
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _tasks[taskKey] = next;
    await _db.upsertDownload(next);
    notifyListeners();
    _pumpQueue();
  }

  Future<void> resume(
    String taskKey, {
    bool startImmediately = false,
  }) async {
    _retryTimers.remove(taskKey)?.cancel();
    _retryAttempts.remove(taskKey);
    final t = _tasks[taskKey];
    if (t == null || t.status == DownloadStatus.completed) return;
    final next = t.copyWith(
      status: DownloadStatus.queued,
      errorMessage: '',
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _tasks[taskKey] = next;
    _queueOrder.putIfAbsent(taskKey, () => _nextQueueOrder++);
    await _db.upsertDownload(next);
    notifyListeners();
    if (startImmediately) {
      await _markPriorityAndPump(taskKey);
    } else {
      _pumpQueue();
    }
  }

  Future<void> delete(String taskKey) async {
    _retryTimers.remove(taskKey)?.cancel();
    _retryAttempts.remove(taskKey);
    _tokens[taskKey]?.cancel('deleted');
    _tokens.remove(taskKey);
    _runningKeys.remove(taskKey);
    _queueOrder.remove(taskKey);
    _priorityOrder.remove(taskKey);
    final t = _tasks.remove(taskKey);
    await _db.deleteDownload(taskKey);
    if (t != null) {
      try {
        if (t.mediaFormat == 'hls') {
          final dir = File(t.localPath).parent;
          if (await dir.exists()) await dir.delete(recursive: true);
        } else {
          final f = File(t.localPath);
          if (await f.exists()) await f.delete();
          final part = File('${t.localPath}.part');
          if (await part.exists()) await part.delete();
        }
      } catch (_) {}
    }
    notifyListeners();
    _pumpQueue();
  }

  Future<void> _markPriorityAndPump(String taskKey) async {
    _priorityOrder[taskKey] = ++_nextPriorityOrder;
    if (_runningKeys.length >= _maxConcurrentTasks) {
      await _preemptOldestRunning(exceptKey: taskKey);
    }
    _pumpQueue();
  }

  Future<void> _preemptOldestRunning({String? exceptKey}) async {
    final candidates = _runningKeys
        .where(
          (k) =>
              k != exceptKey &&
              _tasks[k]?.status == DownloadStatus.downloading,
        )
        .toList();
    if (candidates.isEmpty) return;
    candidates.sort((a, b) {
      final ao = _queueOrder[a] ?? 1 << 30;
      final bo = _queueOrder[b] ?? 1 << 30;
      if (ao != bo) return ao.compareTo(bo);
      final at = _tasks[a]?.createdAt ?? 0;
      final bt = _tasks[b]?.createdAt ?? 0;
      return at.compareTo(bt);
    });
    final victimKey = candidates.first;
    _retryTimers.remove(victimKey)?.cancel();
    _retryAttempts.remove(victimKey);
    _runningKeys.remove(victimKey);
    final token = _tokens.remove(victimKey);
    final victim = _tasks[victimKey];
    if (victim != null) {
      final next = victim.copyWith(
        status: DownloadStatus.queued,
        errorMessage: '',
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      _tasks[victimKey] = next;
      notifyListeners();
      token?.cancel('preempted');
      await _db.upsertDownload(next);
    } else {
      token?.cancel('preempted');
    }
  }

  DownloadTask? _pickNextQueuedTask() {
    final eligible = _tasks.values
        .where(
          (t) =>
              t.status == DownloadStatus.queued &&
              !_runningKeys.contains(t.taskKey) &&
              !_retryTimers.containsKey(t.taskKey),
        )
        .toList();
    if (eligible.isEmpty) return null;

    final prioritized = eligible
        .where((t) => _priorityOrder.containsKey(t.taskKey))
        .toList();
    if (prioritized.isNotEmpty) {
      prioritized.sort((a, b) {
        final ap = _priorityOrder[a.taskKey] ?? 0;
        final bp = _priorityOrder[b.taskKey] ?? 0;
        return bp.compareTo(ap);
      });
      return prioritized.first;
    }

    eligible.sort((a, b) {
      final ao = _queueOrder[a.taskKey] ?? 1 << 30;
      final bo = _queueOrder[b.taskKey] ?? 1 << 30;
      if (ao != bo) return ao.compareTo(bo);
      final ac = a.createdAt.compareTo(b.createdAt);
      if (ac != 0) return ac;
      return a.taskKey.compareTo(b.taskKey);
    });
    return eligible.first;
  }

  void _pumpQueue() {
    while (_runningKeys.length < _maxConcurrentTasks) {
      final next = _pickNextQueuedTask();
      if (next == null) break;
      _priorityOrder.remove(next.taskKey);
      _runningKeys.add(next.taskKey);
      unawaited(_runTask(next));
    }
  }

  Future<void> _updateTask(DownloadTask next, {bool persist = false}) async {
    _tasks[next.taskKey] = next;
    notifyListeners();
    if (persist) {
      await _db.upsertDownload(next);
    }
  }

  Future<void> _runTask(DownloadTask task) async {
    final token = CancelToken();
    _tokens[task.taskKey] = token;
    await _updateTask(
      task.copyWith(
        status: DownloadStatus.downloading,
        errorMessage: '',
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
      persist: true,
    );

    try {
      if (task.mediaFormat == 'hls') {
        await _downloadHls(task, token);
      } else {
        await _downloadDirectFile(task, token);
      }
      if (!token.isCancelled) {
        _retryAttempts.remove(task.taskKey);
        _retryTimers.remove(task.taskKey)?.cancel();
        final latest = _tasks[task.taskKey] ?? task;
        await _updateTask(
          latest.copyWith(
            status: DownloadStatus.completed,
            progress: 1.0,
            errorMessage: '',
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
          persist: true,
        );
      }
    } catch (e) {
      if (!token.isCancelled && _tasks.containsKey(task.taskKey)) {
        // 用户未手动暂停时无限自动重试（退避封顶），避免网络波动/进程中断导致任务停住
        final attempt = _retryAttempts[task.taskKey] ?? 0;
        _retryAttempts[task.taskKey] = attempt + 1;
        final delaySec = computeRetryDelaySeconds(attempt);
        final latest = _tasks[task.taskKey] ?? task;
        await _updateTask(
          latest.copyWith(
            status: DownloadStatus.queued,
            errorMessage: '重试中',
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
          persist: true,
        );
        _retryTimers[task.taskKey]?.cancel();
        _retryTimers[task.taskKey] = Timer(Duration(seconds: delaySec), () {
          _retryTimers.remove(task.taskKey);
          if (_tasks[task.taskKey]?.status == DownloadStatus.queued) {
            _pumpQueue();
          }
        });
      }
    } finally {
      if (identical(_tokens[task.taskKey], token)) {
        _tokens.remove(task.taskKey);
        _runningKeys.remove(task.taskKey);
      }
      _pumpQueue();
    }
  }

  @override
  void dispose() {
    for (final timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    for (final token in _tokens.values) {
      token.cancel('disposed');
    }
    _tokens.clear();
    super.dispose();
  }

  Future<void> _downloadDirectFile(DownloadTask task, CancelToken token) async {
    final partFile = File('${task.localPath}.part');
    await partFile.parent.create(recursive: true);
    var existingLen = await partFile.exists() ? await partFile.length() : 0;

    final resp = await _dio.get<ResponseBody>(
      task.sourceUrl,
      cancelToken: token,
      options: Options(
        responseType: ResponseType.stream,
        headers: existingLen > 0 ? {'Range': 'bytes=$existingLen-'} : null,
      ),
    );

    final statusCode = resp.statusCode ?? 200;
    if (statusCode == 200 && existingLen > 0) {
      existingLen = 0;
    }

    final contentLen =
        int.tryParse(resp.headers.value(HttpHeaders.contentLengthHeader) ?? '') ??
            0;
    final totalBytes = contentLen > 0 ? existingLen + contentLen : 0;

    final sink = partFile.openWrite(
      mode: existingLen > 0 ? FileMode.append : FileMode.write,
    );
    var downloaded = existingLen;
    var lastPersistMs = DateTime.now().millisecondsSinceEpoch;

    try {
      await for (final chunk in resp.data!.stream) {
        if (token.isCancelled) break;
        sink.add(chunk);
        downloaded += chunk.length;
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - lastPersistMs >= 450) {
          lastPersistMs = now;
          final latest = _tasks[task.taskKey] ?? task;
          await _updateTask(
            latest.copyWith(
              downloadedBytes: downloaded,
              totalBytes: totalBytes,
              progress: totalBytes > 0
                  ? (downloaded / totalBytes).clamp(0.0, 0.99)
                  : 0.0,
              updatedAt: now,
            ),
            persist: true,
          );
        }
      }
    } finally {
      await sink.flush();
      await sink.close();
    }

    if (!token.isCancelled) {
      final finalFile = File(task.localPath);
      if (await finalFile.exists()) await finalFile.delete();
      await partFile.rename(task.localPath);
      final latest = _tasks[task.taskKey] ?? task;
      await _updateTask(
        latest.copyWith(
          downloadedBytes: downloaded,
          totalBytes: totalBytes > 0 ? totalBytes : downloaded,
          progress: 1.0,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
        persist: true,
      );
    }
  }

  Future<void> _downloadHls(DownloadTask task, CancelToken token) async {
    final targetDir = File(task.localPath).parent;
    await targetDir.create(recursive: true);

    var playlistUri = Uri.parse(task.sourceUrl);
    var playlistResp = await _dio.get<String>(
      playlistUri.toString(),
      cancelToken: token,
      options: Options(responseType: ResponseType.plain),
    );
    if (playlistResp.realUri.hasScheme) {
      playlistUri = playlistResp.realUri;
    }
    var parsed = HlsPlaylistParser.parse(playlistResp.data ?? '', playlistUri);

    // 若为 Master Playlist，自动选择最高码率子播放列表
    if (parsed.isMaster && parsed.bestVariantUrl != null) {
      playlistUri = Uri.parse(parsed.bestVariantUrl!);
      playlistResp = await _dio.get<String>(
        playlistUri.toString(),
        cancelToken: token,
        options: Options(responseType: ResponseType.plain),
      );
      if (playlistResp.realUri.hasScheme) {
        playlistUri = playlistResp.realUri;
      }
      parsed = HlsPlaylistParser.parse(playlistResp.data ?? '', playlistUri);
    }

    // 离线下载前自动剔除插播广告切片（同时复用用户针对该片源手动恢复/确认的本地标注）
    Map<String, bool> savedAdOverrides = const {};
    try {
      savedAdOverrides = await AppDatabase.instance.getHlsAdOverrides(
        HlsAdRuleTarget(
          videoTitle: task.videoTitle,
          mediaUrl: task.sourceUrl,
          sourceName: task.sourceName,
          episodeTitle: task.episodeTitle,
        ),
      );
    } catch (_) {}
    final cleaned = HlsAdCleaner.cleanMediaPlaylist(
      playlistResp.data ?? '',
      playlistUri,
      overrides: savedAdOverrides,
    );
    if (cleaned.hadAds) {
      parsed = HlsPlaylistParser.parse(cleaned.cleanedM3u8, playlistUri);
    }

    if (parsed.segmentUrls.isEmpty) {
      throw StateError('Empty HLS playlist');
    }

    // 1. 下载 AES-128 密钥
    final keyMap = <String, String>{};
    var keyIdx = 0;
    for (final keyUrl in parsed.keyUrls) {
      final keyName = 'key_$keyIdx.bin';
      keyIdx++;
      final keyFile = File(p.join(targetDir.path, keyName));
      if (!await keyFile.exists()) {
        final keyResp = await _dio.get<List<int>>(
          keyUrl,
          cancelToken: token,
          options: Options(responseType: ResponseType.bytes),
        );
        await keyFile.writeAsBytes(keyResp.data ?? const []);
      }
      keyMap[keyUrl] = keyName;
    }

    // 2. 下载 fMP4 初始化段（如有）
    String? localMapName;
    if (parsed.mapUrl != null) {
      localMapName = 'init.mp4';
      final mapFile = File(p.join(targetDir.path, localMapName));
      if (!await mapFile.exists()) {
        final mapResp = await _dio.get<List<int>>(
          parsed.mapUrl!,
          cancelToken: token,
          options: Options(responseType: ResponseType.bytes),
        );
        await mapFile.writeAsBytes(mapResp.data ?? const []);
      }
    }

    // 3. 预扫本地已缓存切片统计断点起点，避免续传首帧进度先掉回 0%
    final total = parsed.segmentUrls.length;
    final segmentFileMap = <String, String>{};
    for (var i = 0; i < total; i++) {
      final segName = 'seg_${i.toString().padLeft(5, '0')}.ts';
      segmentFileMap[parsed.segmentUrls[i]] = segName;
    }

    final scan = await scanExistingHlsSegments(
      targetDir: targetDir,
      segmentUrls: parsed.segmentUrls,
      segmentFileMap: segmentFileMap,
    );
    var completed = scan.completedCount;
    var totalBytes = scan.existingBytes;
    final pendingIndices = scan.pendingIndices;

    var lastReportMs = DateTime.now().millisecondsSinceEpoch;
    if (completed > 0 && !token.isCancelled) {
      final latest = _tasks[task.taskKey] ?? task;
      await _updateTask(
        latest.copyWith(
          completedSegments: completed,
          totalSegments: total,
          downloadedBytes: totalBytes,
          progress: (completed / total).clamp(0.0, 0.99),
          updatedAt: lastReportMs,
        ),
        persist: false,
      );
    }

    // 4. 6 线程并发仅下载缺失切片
    var nextPendingPos = 0;

    Future<void> worker() async {
      while (!token.isCancelled) {
        final pos = nextPendingPos++;
        if (pos >= pendingIndices.length) break;
        final idx = pendingIndices[pos];
        final segUrl = parsed.segmentUrls[idx];
        final segName = segmentFileMap[segUrl]!;
        final segFile = File(p.join(targetDir.path, segName));

        var ok = false;
        for (var attempt = 0; attempt < 3 && !token.isCancelled; attempt++) {
          try {
            final r = await _dio.get<List<int>>(
              segUrl,
              cancelToken: token,
              options: Options(responseType: ResponseType.bytes),
            );
            final bytes = r.data ?? const <int>[];
            if (bytes.isNotEmpty) {
              await segFile.writeAsBytes(bytes);
              totalBytes += bytes.length;
              ok = true;
              break;
            }
          } catch (_) {
            if (attempt == 2) rethrow;
            await Future<void>.delayed(
              Duration(milliseconds: 350 * (attempt + 1)),
            );
          }
        }
        if (ok) completed++;

        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - lastReportMs >= 400 || completed == total) {
          lastReportMs = now;
          final latest = _tasks[task.taskKey] ?? task;
          await _updateTask(
            latest.copyWith(
              completedSegments: completed,
              totalSegments: total,
              downloadedBytes: totalBytes,
              progress: (completed / total).clamp(0.0, 0.99),
              updatedAt: now,
            ),
            persist: true,
          );
        }
      }
    }

    await Future.wait(List.generate(_hlsWorkers, (_) => worker()));
    if (token.isCancelled) return;

    // 4. 写入本地 index.m3u8
    final localM3u8 = HlsPlaylistParser.rewriteToLocal(
      lines: parsed.mediaLines,
      baseUri: playlistUri,
      segmentFileMap: segmentFileMap,
      keyFileMap: keyMap,
      localMapFilename: localMapName,
    );
    await File(task.localPath).writeAsString(localM3u8);
  }

  /// 预扫目录中已存在的有效切片，返回已完成数量、字节数与待下载下标
  static Future<({
    int completedCount,
    int existingBytes,
    List<int> pendingIndices,
  })> scanExistingHlsSegments({
    required Directory targetDir,
    required List<String> segmentUrls,
    required Map<String, String> segmentFileMap,
  }) async {
    var completed = 0;
    var existingBytes = 0;
    final pending = <int>[];
    for (var i = 0; i < segmentUrls.length; i++) {
      final segName = segmentFileMap[segmentUrls[i]];
      if (segName == null) {
        pending.add(i);
        continue;
      }
      final segFile = File(p.join(targetDir.path, segName));
      if (await segFile.exists()) {
        final len = await segFile.length();
        if (len > 0) {
          existingBytes += len;
          completed++;
          continue;
        }
      }
      pending.add(i);
    }
    return (
      completedCount: completed,
      existingBytes: existingBytes,
      pendingIndices: pending,
    );
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
