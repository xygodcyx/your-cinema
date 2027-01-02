import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/ui/responsive.dart';
import '../../data/db/app_database.dart';
import '../../data/models/chart_models.dart';
import '../../data/models/media_models.dart';
import '../../data/models/platform_models.dart';
import '../../data/models/video_models.dart';
import '../../services/download_manager.dart';
import '../../services/local_media_server.dart';
import '../../services/local_search_index.dart';
import '../../services/platforms/platform_sync_service.dart';
import '../../services/series_auto_download_service.dart';
import '../../services/stream_speed_tester.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/cast_sheet.dart';
import '../widgets/loading_progress_bar.dart';
import '../widgets/poster_image.dart';
import '../widgets/skeleton.dart';
import '../widgets/swipe_navigation.dart';
import '../widgets/tactile_widgets.dart';
import '../widgets/video_meta_card.dart';
import 'home_shell.dart';
import 'people_page.dart';
import 'player_page.dart';
import 'video_detail_page.dart';

enum LibrarySection {
  saved('已存', '搜索已存影片', Icons.bookmark_outline_rounded, Icons.bookmark_rounded),
  following('追片', '搜索追片剧集', Icons.autorenew_rounded, Icons.autorenew_rounded),
  watchlist(
    '想看',
    '搜索想看列表',
    Icons.favorite_outline_rounded,
    Icons.favorite_rounded,
  ),
  history('历史', '搜索观看历史', Icons.history_rounded, Icons.history_rounded),
  downloads(
    '下载',
    '搜索下载任务',
    Icons.download_outlined,
    Icons.download_rounded,
  );

  const LibrarySection(this.label, this.searchHint, this.icon, this.activeIcon);

  final String label;
  final String searchHint;
  final IconData icon;
  final IconData activeIcon;
}

/// 片库各分类统一筛选器（支持中文子串、去标点归一、拼音与首字母匹配）
class LibraryFilter {
  static final RegExp _asciiQueryRegex = RegExp(r'^[a-z0-9]+$');

  static bool matches(String rawQuery, Iterable<String> fields) {
    final q = rawQuery.trim();
    if (q.isEmpty) return true;
    final lowerQ = q.toLowerCase();
    final normQ = TextNormalizer.normalize(q);
    final checkPinyin = normQ.length >= 2 && _asciiQueryRegex.hasMatch(normQ);

    for (final raw in fields) {
      if (raw.isEmpty) continue;
      if (raw.toLowerCase().contains(lowerQ)) return true;
      if (normQ.isNotEmpty) {
        final normField = TextNormalizer.normalize(raw);
        if (normField.contains(normQ)) return true;
      }
      if (checkPinyin) {
        final py = LocalSearchIndex.computePinyinFields(raw);
        if (py.fullPinyin.contains(normQ) || py.initials.contains(normQ)) {
          return true;
        }
      }
    }
    return false;
  }
}

class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    this.isActive = true,
    this.onJumpSearch,
    this.initialSection = LibrarySection.saved,
    this.requestedSection,
    this.selectionSeq = 0,
  });

  final bool isActive;
  final VoidCallback? onJumpSearch;
  final LibrarySection initialSection;
  final LibrarySection? requestedSection;
  final int selectionSeq;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage>
    with AutomaticKeepAliveClientMixin {
  late PageController _pageController;
  late LibrarySection _activeSection;
  TabSwipeCoordinator? _registeredCoord;
  Timer? _activeRefreshTimer;
  final TextEditingController _filterCtrl = TextEditingController();

  List<VideoItem> _localVideos = const [];
  List<WatchHistoryEntry> _history = const [];
  final Set<String> _expandedDownloadGroups = {};
  String _filterQuery = '';
  bool _loading = true;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _activeSection =
        (widget.selectionSeq > 0 && widget.requestedSection != null)
            ? widget.requestedSection!
            : widget.initialSection;
    _pageController = PageController(initialPage: _activeSection.index);
    _reloadAll();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final coord = TabSwipeScope.maybeOf(context);
    if (coord != _registeredCoord) {
      _registeredCoord?.unregisterInnerPage(1, _pageController);
      _registeredCoord = coord;
      if (coord != null) {
        final fromRight = coord.consumePendingEdgeEntry(1);
        final hasExplicitRequest =
            widget.selectionSeq > 0 && widget.requestedSection != null;
        if (fromRight != null && !hasExplicitRequest) {
          final target = fromRight
              ? LibrarySection.values.last
              : LibrarySection.values.first;
          if (target != _activeSection) {
            _activeSection = target;
            if (_pageController.hasClients) {
              _pageController.jumpToPage(target.index);
            } else {
              _pageController.dispose();
              _pageController = PageController(initialPage: target.index);
            }
          }
        }
        coord.registerInnerPage(
          1,
          InnerTabRegistration(
            controller: _pageController,
            tabCount: LibrarySection.values.length,
            onJumpToTab: _jumpToSectionFromSwipe,
          ),
        );
      }
    }
  }

  void _jumpToSectionFromSwipe(int idx) {
    final next =
        LibrarySection.values[idx.clamp(0, LibrarySection.values.length - 1)];
    if (_activeSection != next && mounted) {
      setState(() => _activeSection = next);
    }
    if (_pageController.hasClients) {
      _pageController.jumpToPage(next.index);
    }
  }

  @override
  void didUpdateWidget(covariant LibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectionSeq != oldWidget.selectionSeq &&
        widget.requestedSection != null) {
      _activeRefreshTimer?.cancel();
      _selectSection(widget.requestedSection!);
      _reloadAll();
    } else if (widget.isActive && !oldWidget.isActive) {
      // 等横滑切页动画稳定后再执行 SQLite 与平台重载，避免动画中段掉帧
      _activeRefreshTimer?.cancel();
      _activeRefreshTimer = Timer(const Duration(milliseconds: 220), () {
        if (!mounted || !widget.isActive) return;
        _reloadAll();
        context.read<PlatformSyncService>().reload();
      });
    } else if (!widget.isActive && oldWidget.isActive) {
      _activeRefreshTimer?.cancel();
    }
  }

  Future<void> _reloadAll() async {
    final db = AppDatabase.instance;
    final results = await Future.wait([
      db.getLibraryVideos(limit: 200),
      db.getWatchHistory(limit: 120),
    ]);
    if (!mounted) return;
    setState(() {
      _localVideos = results[0] as List<VideoItem>;
      _history = results[1] as List<WatchHistoryEntry>;
      _loading = false;
    });
  }

  void _selectSection(LibrarySection section) {
    if (_activeSection == section) return;
    _registeredCoord?.resetActiveDrag();
    final prev = _activeSection;
    setState(() => _activeSection = section);
    if (_pageController.hasClients) {
      if ((section.index - prev.index).abs() == 1) {
        _pageController.animateToPage(
          section.index,
          duration: const Duration(milliseconds: 220),
          curve: Curves.fastEaseInToSlowEaseOut,
        );
      } else {
        // 跨多格点击直接跳至目标页，避免途经中间页触发逐格闪烁
        _pageController.jumpToPage(section.index);
      }
    }
  }

  String _videoGroupKey({required String title, int? videoId}) =>
      DownloadManager.buildVideoGroupKey(
        videoTitle: title,
        videoId: videoId,
      );

  bool _isVideoFollowed(
    SeriesAutoDownloadService? svc, {
    required String title,
    int? videoId,
  }) {
    final rule = svc?.ruleForGroup(
      _videoGroupKey(title: title, videoId: videoId),
    );
    return rule?.enabled ?? false;
  }

  VideoSourceLine? _pickSubscriptionLine(
    VideoItem? video, {
    String? preferredSourceName,
  }) {
    if (video == null || video.sources.isEmpty) return null;
    final preferred = preferredSourceName?.trim() ?? '';
    if (preferred.isNotEmpty) {
      final matched = video.sources
          .where(
            (l) =>
                l.sourceName.trim() == preferred && l.episodes.isNotEmpty,
          )
          .firstOrNull;
      if (matched != null) return matched;
    }
    final sorted = StreamSpeedTester.sortLinesBySpeed(video.sources);
    for (final line in sorted) {
      if (line.episodes.isNotEmpty) return line;
    }
    return video.sources.first;
  }

  Future<void> _toggleVideoFollowing({
    required String title,
    int? videoId,
    String coverUrl = '',
    VideoItem? video,
    String? preferredSourceName,
    VideoItem? fallbackVideo,
  }) async {
    final svc = context.read<SeriesAutoDownloadService?>();
    if (svc == null) {
      AppSnackBar.show(context, '追片服务不可用');
      return;
    }
    final groupKey = _videoGroupKey(
      title: title,
      videoId: videoId ?? video?.id,
    );
    final existing = svc.ruleForGroup(groupKey);
    if (existing != null && existing.enabled) {
      final ok = await _confirmDestructive(
        title: '关闭追片下载',
        content: '将移除「$title」的追片规则，之后不再自动检查更新。',
        confirmLabel: '移除',
      );
      if (!ok || !mounted) return;
      await svc.unsubscribe(groupKey);
      if (!mounted) return;
      AppSnackBar.show(context, '已关闭追片下载 $title');
      return;
    }

    var resolved = video;
    final lookupId = videoId ?? resolved?.id;
    try {
      if (resolved == null || resolved.sources.isEmpty) {
        if (lookupId != null) {
          resolved ??= await AppDatabase.instance.getVideoById(lookupId);
        }
        resolved ??= await AppDatabase.instance.findVideoByTitleOrDouban(
          title: title,
        );
      }
    } catch (_) {}
    resolved ??= fallbackVideo;
    final baseVideo = resolved ??
        VideoItem(
          normalizedKey: TextNormalizer.canonicalTitleKey(title),
          title: title,
          coverUrl: coverUrl,
          primarySourceName: preferredSourceName ?? '',
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
    final line = _pickSubscriptionLine(
      baseVideo,
      preferredSourceName: preferredSourceName,
    );
    final res = await svc.subscribe(video: baseVideo, sourceLine: line);
    if (!mounted) return;
    if (res.blockedBySource != null) {
      AppSnackBar.show(
        context,
        '已使用「${res.blockedBySource}」下载，请先删除旧下载后再开启追片',
      );
      return;
    }
    AppSnackBar.show(
      context,
      '已开启追片下载 $title',
      actionLabel: '去查看',
      onAction: () => HomeShell.jumpToLibrary(LibrarySection.following),
    );
  }

  void _pushOnlineDetail(VideoItem video) {
    Navigator.of(context)
        .push(
      SmoothPageRoute<void>(
        builder: (_) => VideoDetailPage.fromVideo(
          video: video,
          fetchFreshSources: true,
        ),
      ),
    )
        .then((_) => _reloadAll());
  }

  VideoItem _watchlistFallbackVideo(PlatformSyncItem item) => VideoItem(
        normalizedKey: TextNormalizer.canonicalTitleKey(item.title),
        title: item.title,
        coverUrl: item.coverUrl,
        typeName: item.genres,
        year: item.year,
        releaseDate: item.releaseDate,
        director: item.director,
        actors: item.actors,
        score: item.score,
        doubanId: item.platform == MediaPlatform.douban ? item.externalId : '',
        updatedAt: item.updatedAt,
      );

  Future<VideoItem?> _resolveWatchlistVideo(PlatformSyncItem item) async {
    if (item.matchedVideoId == null) return null;
    try {
      return await AppDatabase.instance.getVideoById(item.matchedVideoId!);
    } catch (_) {
      return null;
    }
  }

  Future<void> _openWatchlistOnlineDetail(PlatformSyncItem item) async {
    final video = await _resolveWatchlistVideo(item);
    if (!mounted) return;
    _pushOnlineDetail(video ?? _watchlistFallbackVideo(item));
  }

  Future<void> _toggleWatchlistFollowing(PlatformSyncItem item) async {
    final video = await _resolveWatchlistVideo(item);
    if (!mounted) return;
    await _toggleVideoFollowing(
      title: item.title,
      videoId: video?.id ?? item.matchedVideoId,
      coverUrl: item.coverUrl,
      video: video,
      fallbackVideo: _watchlistFallbackVideo(item),
    );
  }

  VideoItem _historyFallbackVideo(WatchHistoryEntry h) => VideoItem(
        normalizedKey: TextNormalizer.canonicalTitleKey(h.videoTitle),
        title: h.videoTitle,
        coverUrl: h.coverUrl,
        primarySourceName: h.sourceName,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );

  Future<VideoItem?> _resolveHistoryVideo(WatchHistoryEntry h) async {
    try {
      final video = await AppDatabase.instance.getVideoById(h.videoId);
      if (video != null) return video;
      return await AppDatabase.instance.findVideoByTitleOrDouban(
        title: h.videoTitle,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _openHistoryOnlineDetail(WatchHistoryEntry h) async {
    final video = await _resolveHistoryVideo(h);
    if (!mounted) return;
    _pushOnlineDetail(video ?? _historyFallbackVideo(h));
  }

  Future<void> _toggleHistoryFollowing(WatchHistoryEntry h) async {
    final video = await _resolveHistoryVideo(h);
    if (!mounted) return;
    await _toggleVideoFollowing(
      title: h.videoTitle,
      videoId: video?.id ?? h.videoId,
      coverUrl: h.coverUrl,
      video: video,
      fallbackVideo: _historyFallbackVideo(h),
    );
  }

  Future<void> _openBindPlatformDialog(
    MediaPlatform initialPlatform, [
    PlatformAccount? existing,
  ]) async {
    final syncSvc = context.read<PlatformSyncService>();
    var platform = existing?.platform ?? initialPlatform;
    final idCtrl = TextEditingController(
      text: existing?.identifier ??
          (platform == MediaPlatform.miniprogram
              ? MediaPlatform.defaultMiniprogramServer
              : ''),
    );
    final nameCtrl = TextEditingController(text: existing?.displayName ?? '');
    final tokenCtrl = TextEditingController(text: existing?.token ?? '');
    final userCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    var includeDoing = existing?.includeDoing ?? false;
    var autoSync = existing?.autoSync ?? true;
    // 小程序支持账号密码登录（换取同步令牌）或直接粘贴小程序「同步码」
    var mpUseToken = (existing?.token ?? '').isNotEmpty;
    var submitting = false;
    var errorText = '';

    PlatformAccount? resolvedAccount;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final isMiniprogram = platform == MediaPlatform.miniprogram;

          Future<void> handleSubmit() async {
            if (submitting) return;
            final identifier = idCtrl.text.trim();
            if (identifier.isEmpty) {
              setDialogState(() => errorText = '请填写${platform.identifierLabel}');
              return;
            }

            var finalToken = tokenCtrl.text.trim();
            var finalDisplayName = nameCtrl.text.trim();

            if (isMiniprogram) {
              setDialogState(() {
                submitting = true;
                errorText = '';
              });
              try {
                if (mpUseToken) {
                  final remoteName = await syncSvc.verifyMiniprogramToken(
                    serverUrl: identifier,
                    token: finalToken,
                  );
                  if (finalDisplayName.isEmpty && remoteName.isNotEmpty) {
                    finalDisplayName = remoteName;
                  }
                } else {
                  final auth = await syncSvc.loginMiniprogram(
                    serverUrl: identifier,
                    username: userCtrl.text.trim(),
                    password: passCtrl.text,
                  );
                  finalToken = auth.token;
                  if (finalDisplayName.isEmpty && auth.displayName.isNotEmpty) {
                    finalDisplayName = auth.displayName;
                  }
                }
              } catch (e) {
                final msg = e is StateError ? e.message : '连接失败';
                if (ctx.mounted) {
                  setDialogState(() {
                    submitting = false;
                    errorText = msg;
                  });
                }
                return;
              }
            }

            resolvedAccount = PlatformAccount(
              id: existing?.id,
              platform: platform,
              identifier: identifier,
              displayName: finalDisplayName,
              token: finalToken,
              includeDoing: includeDoing,
              autoSync: autoSync,
              enabled: existing?.enabled ?? true,
              createdAt:
                  existing?.createdAt ?? DateTime.now().millisecondsSinceEpoch,
            );
            if (ctx.mounted) Navigator.of(ctx).pop();
          }

          return AlertDialog(
            title: Text(existing == null ? '绑定平台' : '编辑平台'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (existing == null)
                    DropdownButtonFormField<MediaPlatform>(
                      initialValue: platform,
                      decoration: const InputDecoration(labelText: '平台'),
                      items: MediaPlatform.values
                          .map(
                            (p) => DropdownMenuItem(
                              value: p,
                              child: Text(p.label),
                            ),
                          )
                          .toList(),
                      onChanged: submitting
                          ? null
                          : (v) {
                              if (v == null) return;
                              setDialogState(() {
                                final prevWasMp =
                                    platform == MediaPlatform.miniprogram;
                                platform = v;
                                errorText = '';
                                if (v == MediaPlatform.miniprogram &&
                                    idCtrl.text.trim().isEmpty) {
                                  idCtrl.text =
                                      MediaPlatform.defaultMiniprogramServer;
                                } else if (prevWasMp &&
                                    v != MediaPlatform.miniprogram &&
                                    idCtrl.text.trim() ==
                                        MediaPlatform
                                            .defaultMiniprogramServer) {
                                  idCtrl.clear();
                                }
                              });
                            },
                    ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: idCtrl,
                    enabled: !submitting,
                    decoration: InputDecoration(
                      labelText: platform.identifierLabel,
                      hintText: platform.identifierHint,
                    ),
                  ),
                  if (isMiniprogram) ...[
                    const SizedBox(height: 12),
                    SegmentedButton<bool>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment<bool>(
                          value: false,
                          label: Text('账号登录'),
                        ),
                        ButtonSegment<bool>(
                          value: true,
                          label: Text('同步码'),
                        ),
                      ],
                      selected: {mpUseToken},
                      onSelectionChanged: submitting
                          ? null
                          : (s) => setDialogState(() {
                                mpUseToken = s.first;
                                errorText = '';
                              }),
                    ),
                    const SizedBox(height: 10),
                    if (!mpUseToken) ...[
                      TextField(
                        controller: userCtrl,
                        enabled: !submitting,
                        decoration: const InputDecoration(labelText: '用户名'),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: passCtrl,
                        enabled: !submitting,
                        obscureText: true,
                        decoration: const InputDecoration(labelText: '密码'),
                      ),
                    ] else
                      TextField(
                        controller: tokenCtrl,
                        enabled: !submitting,
                        decoration: const InputDecoration(
                          labelText: '同步码',
                          hintText: '小程序「我的」页复制',
                        ),
                      ),
                  ] else ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(labelText: '备注名（可选）'),
                    ),
                    if (platform != MediaPlatform.letterboxd) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: tokenCtrl,
                        decoration: InputDecoration(
                          labelText: platform.tokenLabel,
                        ),
                      ),
                    ],
                  ],
                  if (platform == MediaPlatform.douban ||
                      platform == MediaPlatform.bangumi)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('同时同步在看'),
                      value: includeDoing,
                      onChanged: (v) => setDialogState(() => includeDoing = v),
                    ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('切回自动同步'),
                    value: autoSync,
                    onChanged: submitting
                        ? null
                        : (v) => setDialogState(() => autoSync = v),
                  ),
                  if (errorText.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        errorText,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              if (existing?.id != null)
                TextButton(
                  onPressed: submitting
                      ? null
                      : () async {
                          final ok = await _confirmDestructive(
                            title: '删除同步账号',
                            content: '将删除该同步账号及其保存的连接配置。',
                          );
                          if (!ok) return;
                          if (!ctx.mounted) return;
                          Navigator.of(ctx).pop();
                          await syncSvc.deleteAccount(existing!.id!);
                        },
                  child: const Text('删除'),
                ),
              TextButton(
                onPressed: submitting ? null : () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: submitting ? null : handleSubmit,
                child: Text(submitting ? '连接中' : '保存'),
              ),
            ],
          );
        },
      ),
    );

    idCtrl.dispose();
    nameCtrl.dispose();
    tokenCtrl.dispose();
    userCtrl.dispose();
    passCtrl.dispose();

    final accountToSave = resolvedAccount;
    if (accountToSave == null || !mounted) return;

    final saved = await syncSvc.saveAccount(accountToSave);
    await syncSvc.syncAccount(saved);
    await _reloadAll();
  }

  Future<void> _confirmClearHistory() async {
    final ok = await _confirmDestructive(
      title: '清空观看历史',
      content: '将清除本机记录的全部观看历史，且无法恢复。',
      confirmLabel: '清空',
    );
    if (!ok || !mounted) return;
    await AppDatabase.instance.clearWatchHistory();
    await _reloadAll();
  }

  Future<bool> _confirmDestructive({
    required String title,
    String? content,
    String confirmLabel = '删除',
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: content == null ? null : Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _checkFollowingUpdates(SeriesAutoDownloadService svc) async {
    final found = await svc.checkAllNow(reason: 'manual');
    if (!mounted) return;
    AppSnackBar.show(
      context,
      found > 0 ? '发现 $found 集更新，已开始自动下载' : '暂无新集更新',
    );
  }

  Future<void> _openSubscriptionDetail(SeriesAutoDownloadRule sub) async {
    VideoItem? video;
    try {
      if (sub.videoId != null) {
        video = await AppDatabase.instance.getVideoById(sub.videoId!);
      }
      video ??= await AppDatabase.instance.findVideoByTitleOrDouban(
        title: sub.videoTitle,
      );
    } catch (_) {}
    if (!mounted) return;

    await Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (_) => video != null
            ? VideoDetailPage.fromVideo(video: video)
            : VideoDetailPage.fromChart(
                entry: ChartEntry(
                  chartKey: '',
                  rank: 0,
                  doubanId: '',
                  title: sub.videoTitle,
                  coverUrl: sub.coverUrl,
                  updatedAt: sub.lastUpdatedAt,
                ),
              ),
      ),
    );
    if (mounted) await _reloadAll();
  }

  @override
  void dispose() {
    _activeRefreshTimer?.cancel();
    _registeredCoord?.unregisterInnerPage(1, _pageController);
    _pageController.dispose();
    _filterCtrl.dispose();
    super.dispose();
  }

  int _sectionCount(
    LibrarySection section, {
    required int followingCount,
    required int watchlistCount,
    required int downloadsCount,
  }) {
    return switch (section) {
      LibrarySection.saved => _localVideos.length,
      LibrarySection.following => followingCount,
      LibrarySection.watchlist => watchlistCount,
      LibrarySection.history => _history.length,
      LibrarySection.downloads => downloadsCount,
    };
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final dm = context.watch<DownloadManager>();
    final downloadGroups = dm.groupedTasks;
    final syncSvc = context.watch<PlatformSyncService>();
    final seriesSvc = context.watch<SeriesAutoDownloadService?>();
    final subscriptions =
        seriesSvc?.subscriptions ?? const <SeriesAutoDownloadRule>[];
    final cs = Theme.of(context).colorScheme;
    final hasTabScope = TabSwipeScope.maybeOf(context) != null;

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 48,
        title: const Text('片库'),
        actions: [
          TextButton.icon(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: () {
              Navigator.of(context).push(
                SmoothPageRoute<void>(
                  builder: (_) => const PeoplePage(),
                ),
              );
            },
            icon: const Icon(Icons.people_outline_rounded, size: 18),
            label: const Text('影人'),
          ),
          if (widget.onJumpSearch != null)
            IconButton(
              tooltip: '全站搜索',
              onPressed: widget.onJumpSearch,
              icon: const Icon(Icons.search_rounded, size: 22),
            ),
          IconButton(
            tooltip: '刷新',
            onPressed: () {
              _reloadAll();
              syncSvc.reload();
              if (_activeSection == LibrarySection.following &&
                  seriesSvc != null &&
                  subscriptions.isNotEmpty) {
                unawaited(_checkFollowingUpdates(seriesSvc));
              }
            },
            icon: const Icon(Icons.refresh_rounded, size: 22),
          ),
        ],
      ),
      body: ResponsiveCenter(
        maxWidth: 1080,
        child: Column(
          children: [
            // 5 分类等宽单行完整展示 + 1:1 跟手滑动胶囊指示条
            RepaintBoundary(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                child: Container(
                  height: 38,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: LayoutBuilder(
                    builder: (_, box) {
                      const count = 5;
                      final segW = box.maxWidth / count;
                      return Stack(
                        children: [
                          AnimatedBuilder(
                            animation: _pageController,
                            builder: (_, _) {
                              final page = (_pageController.hasClients &&
                                      _pageController
                                          .position.hasContentDimensions)
                                  ? (_pageController.page ??
                                          _activeSection.index.toDouble())
                                      .clamp(0.0, (count - 1).toDouble())
                                  : _activeSection.index.toDouble();
                              return Positioned(
                                left: page * segW,
                                top: 0,
                                bottom: 0,
                                width: segW,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: cs.primary,
                                    borderRadius: BorderRadius.circular(9),
                                  ),
                                ),
                              );
                            },
                          ),
                          Row(
                            children: [
                              for (final sec in LibrarySection.values)
                                Expanded(
                                  child: _SectionSegmentItem(
                                    label: sec.label,
                                    count: _sectionCount(
                                      sec,
                                      followingCount: subscriptions.length,
                                      watchlistCount: syncSvc.items.length,
                                      downloadsCount: downloadGroups.length,
                                    ),
                                    selected: sec == _activeSection,
                                    onTap: () => _selectSection(sec),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          // 全分类统一即时筛选栏 + 右侧当前分类上下文操作
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
            child: Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 38,
                    child: TextField(
                      controller: _filterCtrl,
                      onChanged: (v) => setState(() => _filterQuery = v),
                      decoration: InputDecoration(
                        hintText: _activeSection.searchHint,
                        prefixIcon: const Icon(Icons.search_rounded, size: 18),
                        suffixIcon: _filterQuery.isNotEmpty
                            ? IconButton(
                                visualDensity: VisualDensity.compact,
                                onPressed: () {
                                  _filterCtrl.clear();
                                  setState(() => _filterQuery = '');
                                },
                                icon: const Icon(Icons.close_rounded, size: 16),
                              )
                            : null,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                      ),
                    ),
                  ),
                ),
                ..._buildSectionAction(
                  cs: cs,
                  syncSvc: syncSvc,
                  seriesSvc: seriesSvc,
                  subscriptions: subscriptions,
                ),
              ],
            ),
          ),
          Expanded(
            child: PageView(
              controller: _pageController,
              physics: hasTabScope
                  ? const NeverScrollableScrollPhysics(
                      parent: ClampingScrollPhysics(),
                    )
                  : const ClampingScrollPhysics(),
              onPageChanged: (idx) {
                final next = LibrarySection.values[idx];
                if (next != _activeSection) {
                  setState(() => _activeSection = next);
                }
              },
              children: [
                KeepAlivePage(child: _buildSavedView(seriesSvc: seriesSvc)),
                KeepAlivePage(
                  child: _buildFollowingView(
                    seriesSvc: seriesSvc,
                    subscriptions: subscriptions,
                    downloadGroups: downloadGroups,
                  ),
                ),
                KeepAlivePage(
                  child: _buildWatchlistView(
                    syncSvc,
                    seriesSvc: seriesSvc,
                  ),
                ),
                KeepAlivePage(
                  child: _buildHistoryView(seriesSvc: seriesSvc),
                ),
                KeepAlivePage(
                  child: _buildDownloadsView(
                    downloadGroups,
                    dm: dm,
                    seriesSvc: seriesSvc,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  List<Widget> _buildSectionAction({
    required ColorScheme cs,
    required PlatformSyncService syncSvc,
    required SeriesAutoDownloadService? seriesSvc,
    required List<SeriesAutoDownloadRule> subscriptions,
  }) {
    switch (_activeSection) {
      case LibrarySection.following:
        if (seriesSvc == null || subscriptions.isEmpty) return const [];
        return [
          const SizedBox(width: 6),
          TextButton.icon(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: seriesSvc.isChecking
                ? null
                : () => _checkFollowingUpdates(seriesSvc),
            icon: seriesSvc.isChecking
                ? const SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(strokeWidth: 1.8),
                  )
                : const Icon(Icons.refresh_rounded, size: 16),
            label: Text(seriesSvc.isChecking ? '检测中' : '查更新'),
          ),
        ];
      case LibrarySection.watchlist:
        if (syncSvc.accounts.isEmpty) return const [];
        return [
          const SizedBox(width: 6),
          if (syncSvc.isSyncing)
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: syncSvc.cancelSync,
              child: const Text('停止'),
            )
          else
            TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: () async {
                await syncSvc.syncAll();
                await _reloadAll();
              },
              icon: const Icon(Icons.sync_rounded, size: 16),
              label: const Text('同步'),
            ),
        ];
      case LibrarySection.history:
        if (_history.isEmpty) return const [];
        return [
          const SizedBox(width: 4),
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              foregroundColor: cs.onSurfaceVariant,
            ),
            onPressed: _confirmClearHistory,
            child: const Text('清空'),
          ),
        ];
      case LibrarySection.saved:
        return const [];
      case LibrarySection.downloads:
        return [
          const SizedBox(width: 6),
          TextButton.icon(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: _showLanShareDialog,
            icon: const Icon(Icons.lan_rounded, size: 16),
            label: const Text('局域网共享'),
          ),
        ];
    }
  }

  Future<void> _showLanShareDialog() async {
    final server = LocalMediaServer.instance;
    String? url;
    String? error;
    var starting = true;
    var running = server.isRunning;

    Future<void> start() async {
      starting = true;
      error = null;
      try {
        url = await server.startSharing();
        if (url == null) error = '未找到可用的局域网地址，请检查 WiFi / 热点连接';
      } catch (e) {
        error = '启动共享失败：$e';
      }
      starting = false;
      running = server.isRunning;
    }

    await start();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: const Text('局域网共享'),
              content: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '在电脑或同一局域网内的其它设备浏览器中输入以下地址即可观看已下载的离线视频：',
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    if (starting)
                      const Row(
                        children: [
                          SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: 8),
                          Text('正在启动服务…'),
                        ],
                      )
                    else if (url != null)
                      SelectableText(
                        url!,
                        style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                      )
                    else
                      Text(
                        error ?? '无法启动共享',
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                        ),
                      ),
                    if (!starting && url != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        '请确保其它设备与本机连接同一个 WiFi 或热点，并允许系统防火墙放行该端口。',
                        style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                              color: Theme.of(ctx).colorScheme
                                  .onSurfaceVariant,
                            ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                if (running)
                  TextButton(
                    onPressed: () async {
                      await server.stopSharing();
                      if (!ctx.mounted) return;
                      setDialogState(() {
                        running = false;
                        url = null;
                      });
                      if (mounted) {
                        AppSnackBar.show(context, '已关闭局域网共享');
                      }
                    },
                    child: const Text('停止共享'),
                  )
                else
                  TextButton(
                    onPressed: () async {
                      setDialogState(() => starting = true);
                      await start();
                      if (!ctx.mounted) return;
                      setDialogState(() {});
                    },
                    child: const Text('重新启动'),
                  ),
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('完成'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildSavedView({required SeriesAutoDownloadService? seriesSvc}) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) {
      return const Column(
        children: [
          LoadingProgressBar(label: '加载已存'),
          Expanded(child: SkeletonVideoCardList(count: 5)),
        ],
      );
    }

    final filtered = _localVideos
        .where(
          (v) => LibraryFilter.matches(_filterQuery, [
            v.title,
            v.subtitle,
            v.director,
            v.actors,
            v.tags,
            v.typeName,
            ...v.uniqueSourceNames,
          ]),
        )
        .toList();

    if (filtered.isEmpty) {
      return Center(
        child: Text(
          _filterQuery.trim().isNotEmpty ? '未找到匹配影片' : '暂无已存影片',
          style: TextStyle(color: cs.onSurfaceVariant),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _reloadAll,
      child: ListView.separated(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
        itemCount: filtered.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, idx) {
          final v = filtered[idx];
          final badges = <String>[
            for (final line in v.sources.take(3))
              line.hasSpeedResult
                  ? '${line.sourceName} ${line.speedBadgeText}'
                  : line.sourceName,
          ];
          final followed = _isVideoFollowed(
            seriesSvc,
            title: v.title,
            videoId: v.id,
          );
          return VideoMetaCard(
            title: v.title,
            coverUrl: v.coverUrl,
            score: v.score,
            dateText: v.displayDate,
            region: v.area,
            genres: v.typeName,
            director: v.director,
            actors: v.actors,
            remarks: v.remarks,
            sourceBadges: badges,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '在线详情',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 30,
                    minHeight: 30,
                  ),
                  onPressed: () => _pushOnlineDetail(v),
                  icon: const Icon(Icons.movie_outlined, size: 19),
                ),
                IconButton(
                  tooltip: followed ? '已开启追片下载' : '追片下载',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 30,
                    minHeight: 30,
                  ),
                  onPressed: () => _toggleVideoFollowing(
                    title: v.title,
                    videoId: v.id,
                    coverUrl: v.coverUrl,
                    video: v,
                  ),
                  icon: Icon(
                    followed
                        ? Icons.notifications_active_rounded
                        : Icons.autorenew_rounded,
                    size: 19,
                    color: followed ? cs.primary : null,
                  ),
                ),
                IconButton(
                  tooltip: '删除',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 30,
                    minHeight: 30,
                  ),
                  onPressed: () async {
                    if (v.id == null) return;
                    final ok = await _confirmDestructive(
                      title: '删除「${v.title}」',
                      content: '将从已存列表中移除该影片及其片源信息。',
                    );
                    if (!ok) return;
                    await AppDatabase.instance.deleteVideo(v.id!);
                    await _reloadAll();
                  },
                  icon: const Icon(
                    Icons.delete_outline_rounded,
                    size: 18,
                  ),
                ),
              ],
            ),
            onTap: () => _pushOnlineDetail(v),
          );
        },
      ),
    );
  }

  Widget _buildFollowingView({
    required SeriesAutoDownloadService? seriesSvc,
    required List<SeriesAutoDownloadRule> subscriptions,
    required List<DownloadVideoGroup> downloadGroups,
  }) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    if (seriesSvc != null && !seriesSvc.initialized) {
      return const Column(
        children: [
          LoadingProgressBar(label: '加载追片'),
          Expanded(child: SkeletonVideoCardList(count: 4)),
        ],
      );
    }

    final groupByKey = {
      for (final g in downloadGroups) g.groupKey: g,
    };

    final filtered = subscriptions.where((s) {
      final labelState = FollowingLabelState.fromRule(
        s,
        downloadGroup: groupByKey[s.groupKey],
      );
      return LibraryFilter.matches(_filterQuery, [
        s.videoTitle,
        s.sourceName,
        s.remarks,
        s.lastEpisodeTitle,
        labelState.statusLabel,
        labelState.metaText,
      ]);
    }).toList();

    return Column(
      children: [
        if (seriesSvc != null && seriesSvc.isChecking)
          LoadingProgressBar(
            label: '检查剧集更新',
            progress: seriesSvc.checkProgress,
            detail: seriesSvc.checkTotal > 0
                ? '${seriesSvc.checkDone}/${seriesSvc.checkTotal}'
                : null,
          ),
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  child: Text(
                    _filterQuery.trim().isNotEmpty ? '未找到匹配追片' : '暂无追片',
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () async {
                    if (seriesSvc != null) {
                      await _checkFollowingUpdates(seriesSvc);
                    }
                  },
                  child: ListView.separated(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) {
                      final sub = filtered[idx];
                      final dlGroup = groupByKey[sub.groupKey];
                      final firstDone = dlGroup?.tasks
                          .where((t) => t.status == DownloadStatus.completed)
                          .firstOrNull;
                      final labelState = FollowingLabelState.fromRule(
                        sub,
                        downloadGroup: dlGroup,
                      );
                      final badgeBg = switch (labelState.tone) {
                        FollowingLabelTone.active => cs.primaryContainer,
                        FollowingLabelTone.pending => cs.secondaryContainer,
                        FollowingLabelTone.neutral => cs.surfaceContainerHigh,
                      };
                      final badgeFg = switch (labelState.tone) {
                        FollowingLabelTone.active => cs.onPrimaryContainer,
                        FollowingLabelTone.pending => cs.onSecondaryContainer,
                        FollowingLabelTone.neutral => cs.onSurfaceVariant,
                      };

                      return Card(
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () => _openSubscriptionDetail(sub),
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                PosterImage(
                                  url: sub.coverUrl,
                                  width: 58,
                                  height: 82,
                                  borderRadius: 6,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              sub.videoTitle,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: tt.titleSmall?.copyWith(
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: badgeBg,
                                              borderRadius:
                                                  BorderRadius.circular(5),
                                            ),
                                            child: Text(
                                              labelState.statusLabel,
                                              style: tt.labelSmall?.copyWith(
                                                color: badgeFg,
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (labelState.metaParts.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          labelState.metaText,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: tt.bodySmall?.copyWith(
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 6),
                                      Row(
                                        children: [
                                          if (dlGroup != null &&
                                              firstDone != null) ...[
                                            FilledButton.tonal(
                                              style: FilledButton.styleFrom(
                                                visualDensity:
                                                    VisualDensity.compact,
                                              ),
                                              onPressed: () =>
                                                  _playOfflineGroup(
                                                dlGroup,
                                                firstDone,
                                                preferHistoryEpisode: true,
                                              ),
                                              child: const Text('离线播放'),
                                            ),
                                            const SizedBox(width: 6),
                                          ],
                                          const Spacer(),
                                          IconButton(
                                            tooltip: '在线详情',
                                            visualDensity:
                                                VisualDensity.compact,
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(
                                              minWidth: 30,
                                              minHeight: 30,
                                            ),
                                            onPressed: () =>
                                                _openSubscriptionDetail(sub),
                                            icon: const Icon(
                                              Icons.movie_outlined,
                                              size: 19,
                                            ),
                                          ),
                                          if (seriesSvc != null) ...[
                                            Switch(
                                              value: sub.enabled,
                                              onChanged: (v) => seriesSvc
                                                  .setEnabled(sub.groupKey, v),
                                            ),
                                            IconButton(
                                              tooltip: '移除追片',
                                              visualDensity:
                                                  VisualDensity.compact,
                                              padding: EdgeInsets.zero,
                                              constraints: const BoxConstraints(
                                                minWidth: 30,
                                                minHeight: 30,
                                              ),
                                              onPressed: () async {
                                                final ok =
                                                    await _confirmDestructive(
                                                  title: '移除追片',
                                                  content:
                                                      '将移除「${sub.videoTitle}」的追片规则，之后不再自动检查更新。',
                                                  confirmLabel: '移除',
                                                );
                                                if (!ok) return;
                                                await seriesSvc.unsubscribe(
                                                  sub.groupKey,
                                                );
                                              },
                                              icon: const Icon(
                                                Icons.close_rounded,
                                                size: 18,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildWatchlistView(
    PlatformSyncService syncSvc, {
    required SeriesAutoDownloadService? seriesSvc,
  }) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    if (!syncSvc.initialized) {
      return const Column(
        children: [
          LoadingProgressBar(label: '加载想看'),
          Expanded(child: SkeletonVideoCardList(count: 4)),
        ],
      );
    }
    final accounts = syncSvc.accounts;
    final filtered = syncSvc.items
        .where(
          (item) => LibraryFilter.matches(_filterQuery, [
            item.title,
            item.originalTitle,
            item.director,
            item.actors,
            item.genres,
            item.platform.label,
          ]),
        )
        .toList();

    return Column(
      children: [
        if (accounts.isNotEmpty)
          HorizontalSwipeExclusion(
            child: SizedBox(
              height: 36,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                scrollDirection: Axis.horizontal,
                physics: const ClampingScrollPhysics(),
                itemCount: accounts.length + 1,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, idx) {
                  if (idx == accounts.length) {
                    return ActionChip(
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.add_rounded, size: 15),
                      label: const Text('绑定平台'),
                      onPressed: () =>
                          _openBindPlatformDialog(MediaPlatform.miniprogram),
                    );
                  }
                  final acc = accounts[idx];
                  return InputChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(acc.title),
                    onPressed: () => _openBindPlatformDialog(acc.platform, acc),
                  );
                },
              ),
            ),
          ),
        if (syncSvc.isSyncing)
          LoadingProgressBar(
            label: syncSvc.statusText.isNotEmpty ? syncSvc.statusText : '同步想看',
            progress: syncSvc.syncProgress,
            detail: syncSvc.syncTotal > 0
                ? '${syncSvc.syncDone}/${syncSvc.syncTotal}'
                : null,
          ),
        Expanded(
          child: accounts.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '绑定影视平台账号',
                          style: tt.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: MediaPlatform.values
                              .map(
                                (p) => FilledButton.tonal(
                                  onPressed: () => _openBindPlatformDialog(p),
                                  child: Text(p.label),
                                ),
                              )
                              .toList(),
                        ),
                      ],
                    ),
                  ),
                )
              : filtered.isEmpty
                  ? Center(
                      child: Text(
                        _filterQuery.trim().isNotEmpty
                            ? '未找到匹配想看'
                            : (syncSvc.isSyncing ? '正在同步想看列表' : '暂无同步条目'),
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: () async {
                        await syncSvc.syncAll();
                        await _reloadAll();
                      },
                      child: ListView.separated(
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
                        itemCount: filtered.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, idx) {
                          final item = filtered[idx];
                          final badges = <String>[
                            item.platform.label,
                            item.syncStatus.label,
                            if (item.fastestSummary.isNotEmpty)
                              item.fastestSummary,
                          ];
                          final followed = _isVideoFollowed(
                            seriesSvc,
                            title: item.title,
                            videoId: item.matchedVideoId,
                          );

                          return VideoMetaCard(
                            title: item.title,
                            coverUrl: item.coverUrl,
                            score: item.score,
                            dateText: item.releaseDate.isNotEmpty
                                ? item.releaseDate
                                : item.year,
                            genres: item.genres,
                            director: item.director,
                            actors: item.actors,
                            sourceBadges: badges,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: '在线详情',
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 30,
                                    minHeight: 30,
                                  ),
                                  onPressed: () =>
                                      _openWatchlistOnlineDetail(item),
                                  icon: const Icon(
                                    Icons.movie_outlined,
                                    size: 19,
                                  ),
                                ),
                                IconButton(
                                  tooltip: followed
                                      ? '已开启追片下载'
                                      : '追片下载',
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 30,
                                    minHeight: 30,
                                  ),
                                  onPressed: () =>
                                      _toggleWatchlistFollowing(item),
                                  icon: Icon(
                                    followed
                                        ? Icons.notifications_active_rounded
                                        : Icons.autorenew_rounded,
                                    size: 19,
                                    color: followed ? cs.primary : null,
                                  ),
                                ),
                                if (item.syncStatus ==
                                        PlatformSyncItemStatus.ready &&
                                    item.matchedVideoId != null)
                                  IconButton(
                                    tooltip: '播放最快源',
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 30,
                                      minHeight: 30,
                                    ),
                                    onPressed: () async {
                                      final v = await AppDatabase.instance
                                          .getVideoById(item.matchedVideoId!);
                                      if (!mounted ||
                                          v == null ||
                                          v.sources.isEmpty) {
                                        return;
                                      }
                                      final eps = v.sources.first.episodes;
                                      if (eps.isEmpty) return;
                                      Navigator.of(context)
                                          .push(
                                        SmoothPageRoute<void>(
                                          builder: (_) => PlayerPage(
                                            title: v.title,
                                            mediaUrl: eps.first.url,
                                            video: v,
                                            sourceIndex: 0,
                                            episodeIndex: 0,
                                          ),
                                        ),
                                      )
                                          .then((_) => _reloadAll());
                                    },
                                    icon: Icon(
                                      Icons.play_circle_filled_rounded,
                                      size: 24,
                                      color: cs.primary,
                                    ),
                                  )
                                else
                                  IconButton(
                                    tooltip: '重新匹配',
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 30,
                                      minHeight: 30,
                                    ),
                                    onPressed: () async {
                                      await syncSvc.retryItem(item);
                                      await _reloadAll();
                                    },
                                    icon: const Icon(
                                      Icons.refresh_rounded,
                                      size: 20,
                                    ),
                                  ),
                              ],
                            ),
                            onTap: () => _openWatchlistOnlineDetail(item),
                          );
                        },
                      ),
                    ),
        ),
      ],
    );
  }

  Widget _buildHistoryView({
    required SeriesAutoDownloadService? seriesSvc,
  }) {
    final cs = Theme.of(context).colorScheme;
    if (_loading) {
      return const Column(
        children: [
          LoadingProgressBar(label: '加载历史'),
          Expanded(child: SkeletonVideoCardList(count: 5)),
        ],
      );
    }
    final filtered = _history
        .where(
          (h) => LibraryFilter.matches(_filterQuery, [
            h.videoTitle,
            h.episodeTitle,
            h.sourceName,
          ]),
        )
        .toList();

    if (filtered.isEmpty) {
      return Center(
        child: Text(
          _filterQuery.trim().isNotEmpty ? '未找到匹配历史' : '暂无观看记录',
          style: TextStyle(color: cs.onSurfaceVariant),
        ),
      );
    }

    return ListView.separated(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
      itemCount: filtered.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, idx) {
        final h = filtered[idx];
        final followed = _isVideoFollowed(
          seriesSvc,
          title: h.videoTitle,
          videoId: h.videoId,
        );
        return Card(
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () async {
              final video = await AppDatabase.instance.getVideoById(h.videoId);
              if (!mounted) return;
              if (video != null && video.sources.isNotEmpty) {
                final sortedSources =
                    StreamSpeedTester.sortLinesBySpeed(video.sources);
                final sortedVideo = video.copyWith(sources: sortedSources);
                final selection = StreamSpeedTester.pickBestResumeLine(
                  sources: sortedSources,
                  history: h,
                );
                Navigator.of(context)
                    .push(
                  SmoothPageRoute<void>(
                    builder: (_) => PlayerPage(
                      title: sortedVideo.title,
                      mediaUrl: selection?.episodeUrl ?? h.playUrl,
                      video: sortedVideo,
                      sourceIndex: selection?.sourceIndex ?? 0,
                      episodeIndex: selection?.episodeIndex ?? h.episodeIndex,
                      initialPositionMs: h.positionMs,
                    ),
                  ),
                )
                    .then((_) => _reloadAll());
              } else if (h.playUrl.isNotEmpty) {
                final dm = context.read<DownloadManager>();
                DownloadVideoGroup? localGroup;
                DownloadTask? localTask;
                for (final g in dm.groupedTasks) {
                  for (final t in g.tasks) {
                    if (t.status == DownloadStatus.completed &&
                        t.localPath == h.playUrl) {
                      localGroup = g;
                      localTask = t;
                      break;
                    }
                  }
                  if (localGroup != null) break;
                }
                if (localGroup != null && localTask != null) {
                  await _playOfflineGroup(
                    localGroup,
                    localTask,
                    initialPositionMs: h.positionMs,
                  );
                  return;
                }
                if (!mounted) return;
                Navigator.of(context)
                    .push(
                  SmoothPageRoute<void>(
                    builder: (_) => PlayerPage(
                      title: h.videoTitle,
                      mediaUrl: h.playUrl,
                      video: video,
                      episodeTitle: h.episodeTitle,
                      initialPositionMs: h.positionMs,
                    ),
                  ),
                )
                    .then((_) => _reloadAll());
              }
            },
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  PosterImage(
                    url: h.coverUrl,
                    width: 58,
                    height: 82,
                    borderRadius: 6,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          h.videoTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context)
                              .textTheme
                              .titleSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${h.episodeTitle}  ${h.sourceName}'.trim(),
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: cs.onSurfaceVariant),
                        ),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(
                          value: h.progress,
                          minHeight: 3,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '在线详情',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 30,
                    ),
                    onPressed: () => _openHistoryOnlineDetail(h),
                    icon: const Icon(Icons.movie_outlined, size: 19),
                  ),
                  IconButton(
                    tooltip: followed ? '已开启追片下载' : '追片下载',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 30,
                    ),
                    onPressed: () => _toggleHistoryFollowing(h),
                    icon: Icon(
                      followed
                          ? Icons.notifications_active_rounded
                          : Icons.autorenew_rounded,
                      size: 19,
                      color: followed ? cs.primary : null,
                    ),
                  ),
                  IconButton(
                    tooltip: '删除',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 30,
                    ),
                    onPressed: () async {
                      final ok = await _confirmDestructive(
                        title: '删除观看记录',
                        content: '将删除「${h.videoTitle}」的观看记录。',
                      );
                      if (!ok) return;
                      await AppDatabase.instance.deleteWatchHistory(h.videoId);
                      await _reloadAll();
                    },
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String _downloadStatusText(DownloadTask t) {
    final pct = (t.progress * 100).clamp(0, 100).round();
    return switch (t.status) {
      DownloadStatus.completed => '已完成',
      DownloadStatus.failed => '下载失败',
      DownloadStatus.queued =>
        t.errorMessage == '重试中' ? '等待重试 $pct%' : '等待中 $pct%',
      DownloadStatus.paused => '已暂停 $pct%',
      DownloadStatus.downloading => '下载中 $pct%',
    };
  }

  String _downloadGroupStatusText(DownloadVideoGroup group) {
    final pct = (group.overallProgress * 100).clamp(0, 100).round();
    final total = group.totalCount;
    final done = group.completedCount;
    if (group.isAllCompleted) {
      return total > 1 ? '已下载 $total 集' : '已完成';
    }
    final hasDownloading = group.tasks.any(
      (t) => t.status == DownloadStatus.downloading,
    );
    final hasQueued = group.tasks.any(
      (t) => t.status == DownloadStatus.queued,
    );
    final hasPaused = group.tasks.any(
      (t) => t.status == DownloadStatus.paused,
    );
    final hasFailed = group.tasks.any(
      (t) => t.status == DownloadStatus.failed,
    );
    final status = hasDownloading
        ? '下载中'
        : group.hasRetrying
            ? '重试中'
            : hasQueued
                ? '等待中'
                : hasPaused
                    ? '已暂停'
                    : hasFailed
                        ? '下载失败'
                        : '等待中';
    if (total > 1) {
      return '$status  已完成 $done/$total 集  $pct%';
    }
    return '$status $pct%';
  }

  Future<void> _syncExtrasForGroup(
    DownloadManager dm,
    DownloadVideoGroup group,
  ) async {
    final res = await dm.syncOfflineExtrasForGroup(group);
    if (!mounted) return;
    final parts = <String>[];
    if (res.danmakuCount > 0) parts.add('${res.danmakuCount} 条弹幕');
    if (res.commentCount > 0) parts.add('${res.commentCount} 条短评');
    AppSnackBar.show(
      context,
      parts.isEmpty ? '未找到可补充的弹幕与短评' : '已补全 ${parts.join('  ')}',
    );
  }

  static String _historyEpisodeKey(String rawTitle) {
    final trimmed = rawTitle.trim();
    if (trimmed.isEmpty) return '';
    final cleaned = DownloadManager.cleanDisplayEpisodeName(trimmed).trim();
    final base = cleaned.isNotEmpty ? cleaned : trimmed;
    final identity = SeriesAutoDownloadRule.normalizeEpisodeIdentity(base);
    return (identity.isNotEmpty ? identity : base).toLowerCase();
  }

  static bool _historyMatchesDownloadEpisode(
    WatchHistoryEntry history,
    DownloadTask task, {
    required bool isSingleEpisode,
  }) {
    final historyUrl = history.playUrl.trim();
    if (historyUrl.isNotEmpty && historyUrl == task.localPath) return true;
    final hRaw = history.episodeTitle.trim();
    final tRaw = task.episodeTitle.trim();
    if (hRaw.isEmpty && tRaw.isEmpty) return isSingleEpisode;
    if (hRaw.isEmpty || tRaw.isEmpty) return false;
    if (hRaw == tRaw) return true;

    final hKey = _historyEpisodeKey(hRaw);
    final tKey = _historyEpisodeKey(tRaw);
    if (hKey.isNotEmpty && hKey == tKey) return true;

    final hNum = SeriesAutoDownloadRule.extractEpisodeNumber(hRaw);
    final tNum = SeriesAutoDownloadRule.extractEpisodeNumber(tRaw);
    if (hNum != null || tNum != null) {
      return hNum != null && hNum == tNum;
    }
    // 电影 / 单集资源常以「正片」「HD中字」等不同版本代号命名，单集下载视为同一进度
    return isSingleEpisode;
  }

  Future<void> _playOfflineGroup(
    DownloadVideoGroup group,
    DownloadTask target, {
    bool preferHistoryEpisode = false,
    int? initialPositionMs,
  }) async {
    final completed = group.tasks
        .where((t) => t.status == DownloadStatus.completed)
        .toList();
    if (completed.isEmpty) return;

    VideoItem? stored;
    WatchHistoryEntry? history;
    try {
      if (group.videoId != null) {
        final local = await Future.wait([
          AppDatabase.instance.getVideoById(group.videoId!),
          AppDatabase.instance.getWatchHistoryForVideo(group.videoId!),
        ]);
        stored = local[0] as VideoItem?;
        history = local[1] as WatchHistoryEntry?;
      }
      stored ??= await AppDatabase.instance.findVideoByTitleOrDouban(
        title: group.videoTitle,
      );
      final historyVideoId = stored?.id ?? group.videoId;
      if (history == null && historyVideoId != null) {
        history =
            await AppDatabase.instance.getWatchHistoryForVideo(historyVideoId);
      }
    } catch (_) {}
    if (!mounted) return;

    final isSingleEpisode = completed.length == 1 && group.totalCount <= 1;
    bool matchesHistoryEpisode(DownloadTask t) => history != null &&
        _historyMatchesDownloadEpisode(
          history,
          t,
          isSingleEpisode: isSingleEpisode,
        );

    var selected = target;
    if (preferHistoryEpisode &&
        history != null &&
        (history.episodeTitle.trim().isNotEmpty ||
            history.playUrl.trim().isNotEmpty)) {
      final matchedHistoryTask =
          completed.where(matchesHistoryEpisode).firstOrNull;
      if (matchedHistoryTask != null) {
        selected = matchedHistoryTask;
      }
    }
    if (!completed.any((t) => t.taskKey == selected.taskKey)) {
      selected = completed.first;
    }
    final epIdx = completed.indexWhere((t) => t.taskKey == selected.taskKey);
    var resumePositionMs = initialPositionMs ?? 0;
    if (initialPositionMs == null &&
        history != null &&
        matchesHistoryEpisode(selected)) {
      resumePositionMs = history.positionMs;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final canBundleEpisodes = completed.isNotEmpty &&
        completed.every(
          (t) => !t.localPath.contains('#') && !t.localPath.contains(r'$'),
        );
    final offlineSources = canBundleEpisodes
        ? [
            VideoSourceLine(
              videoId: stored?.id ?? group.videoId ?? 0,
              sourceName: group.sourceName.isNotEmpty ? group.sourceName : '离线',
              playFrom: 'local',
              playUrlRaw: completed
                  .map((t) => '${t.episodeTitle}\$${t.localPath}')
                  .join('#'),
              updatedAt: now,
            ),
          ]
        : const <VideoSourceLine>[];

    final offlineVideo = stored != null
        ? stored.copyWith(sources: offlineSources)
        : VideoItem(
            id: group.videoId,
            normalizedKey: group.groupKey,
            title: group.videoTitle,
            coverUrl: group.coverUrl,
            primarySourceName: group.sourceName,
            updatedAt: now,
            sources: offlineSources,
          );

    await Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (_) => PlayerPage(
          title: group.videoTitle,
          mediaUrl: selected.localPath,
          video: offlineVideo,
          episodeTitle: selected.episodeTitle,
          sourceIndex: 0,
          episodeIndex: epIdx >= 0 ? epIdx : 0,
          initialPositionMs: resumePositionMs,
          isLocalFile: true,
        ),
      ),
    );
    if (mounted) await _reloadAll();
  }

  Future<void> _openOnlineDetail(DownloadVideoGroup group) async {
    VideoItem? stored;
    try {
      if (group.videoId != null) {
        stored = await AppDatabase.instance.getVideoById(group.videoId!);
      }
      stored ??= await AppDatabase.instance.findVideoByTitleOrDouban(
        title: group.videoTitle,
      );
    } catch (_) {}
    if (!mounted) return;

    final video = stored ??
        VideoItem(
          normalizedKey: group.groupKey,
          title: group.videoTitle,
          coverUrl: group.coverUrl,
          primarySourceName: group.sourceName,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
    await Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (_) => VideoDetailPage.fromVideo(
          video: video,
          fetchFreshSources: true,
        ),
      ),
    );
    if (mounted) await _reloadAll();
  }

  Future<void> _confirmDeleteGroup(
    DownloadManager dm,
    DownloadVideoGroup group,
  ) async {
    final ok = await _confirmDestructive(
      title: group.totalCount > 1
          ? '删除「${group.videoTitle}」全部下载'
          : '删除「${group.videoTitle}」离线文件',
      content: group.totalCount > 1
          ? '将移除已添加的 ${group.totalCount} 集离线文件，删除后可重新选择其他片源下载。'
          : '将移除该集离线文件，删除后可重新下载。',
    );
    if (ok) {
      await dm.deleteGroup(group.groupKey);
    }
  }

  Widget _buildDownloadsView(
    List<DownloadVideoGroup> groups, {
    required DownloadManager dm,
    required SeriesAutoDownloadService? seriesSvc,
  }) {
    final cs = Theme.of(context).colorScheme;
    if (!dm.initialized) {
      return const Column(
        children: [
          LoadingProgressBar(label: '加载下载'),
          Expanded(child: SkeletonVideoCardList(count: 4)),
        ],
      );
    }
    final filtered = groups
        .where(
          (g) => LibraryFilter.matches(_filterQuery, [
            g.videoTitle,
            g.sourceName,
            ...g.tasks.map((t) => t.episodeTitle),
          ]),
        )
        .toList();

    if (filtered.isEmpty) {
      return Center(
        child: Text(
          _filterQuery.trim().isNotEmpty ? '未找到匹配下载' : '暂无下载任务',
          style: TextStyle(color: cs.onSurfaceVariant),
        ),
      );
    }

    return ListView.separated(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
      itemCount: filtered.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, idx) => _buildDownloadGroupCard(
        filtered[idx],
        dm: dm,
        hasAutoSub:
            seriesSvc?.isActiveForGroup(filtered[idx].groupKey) ?? false,
      ),
    );
  }

  Widget _buildDownloadGroupCard(
    DownloadVideoGroup group, {
    required DownloadManager dm,
    required bool hasAutoSub,
  }) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final isMulti = group.totalCount > 1;
    final expanded =
        isMulti && _expandedDownloadGroups.contains(group.groupKey);
    final firstCompleted = group.tasks
        .where((t) => t.status == DownloadStatus.completed)
        .firstOrNull;

    final firstEpLabel = isMulti
        ? ''
        : DownloadManager.cleanDisplayEpisodeName(
            group.tasks.first.episodeTitle,
          );
    final summary = !isMulti
        ? (firstEpLabel.isNotEmpty
            ? '$firstEpLabel  ${_downloadStatusText(group.tasks.first)}'
            : _downloadStatusText(group.tasks.first))
        : _downloadGroupStatusText(group);
    final hasActive = group.tasks.any(
      (t) =>
          t.status == DownloadStatus.downloading ||
          t.status == DownloadStatus.queued,
    );
    final hasIncomplete = group.tasks.any(
      (t) => t.status != DownloadStatus.completed,
    );

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: firstCompleted != null
                ? () => _playOfflineGroup(
                      group,
                      firstCompleted,
                      preferHistoryEpisode: true,
                    )
                : (isMulti
                    ? () {
                        setState(() {
                          if (expanded) {
                            _expandedDownloadGroups.remove(group.groupKey);
                          } else {
                            _expandedDownloadGroups.add(group.groupKey);
                          }
                        });
                      }
                    : null),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PosterImage(
                    url: group.coverUrl,
                    width: 56,
                    height: 78,
                    borderRadius: 6,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                group.videoTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tt.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (hasAutoSub) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.primaryContainer,
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  '追片',
                                  style: tt.labelSmall?.copyWith(
                                    color: cs.onPrimaryContainer,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                            if (group.sourceName.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.surfaceContainerHigh,
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  group.sourceName,
                                  style: tt.labelSmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontSize: 10.5,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(
                          value: group.overallProgress,
                          minHeight: 3,
                          borderRadius: BorderRadius.circular(2),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  if (firstCompleted != null)
                                    FilledButton.tonal(
                                      style: FilledButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                        ),
                                        minimumSize: const Size(0, 32),
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      onPressed: () => _playOfflineGroup(
                                        group,
                                        firstCompleted,
                                        preferHistoryEpisode: true,
                                      ),
                                      child: const Text('播放'),
                                    ),
                                  IconButton(
                                    tooltip: '在线详情',
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 30,
                                      minHeight: 30,
                                    ),
                                    onPressed: () => _openOnlineDetail(group),
                                    icon: const Icon(
                                      Icons.movie_outlined,
                                      size: 19,
                                    ),
                                  ),
                                  if (!isMulti && group.isAllCompleted)
                                    OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                        ),
                                        minimumSize: const Size(0, 32),
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      onPressed: () => CastSheet.show(
                                        context,
                                        title:
                                            '${group.videoTitle} ${group.tasks.first.episodeTitle}',
                                        mediaUrl: group.tasks.first.localPath,
                                        isLocalFile: true,
                                      ),
                                      child: const Text('投屏'),
                                    ),
                                  if (hasActive)
                                    OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                        ),
                                        minimumSize: const Size(0, 32),
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      onPressed: () =>
                                          dm.pauseGroup(group.groupKey),
                                      child: Text(isMulti ? '全部暂停' : '暂停'),
                                    )
                                  else if (hasIncomplete)
                                    FilledButton.tonal(
                                      style: FilledButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                        ),
                                        minimumSize: const Size(0, 32),
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      onPressed: () =>
                                          dm.startGroupNow(group.groupKey),
                                      child: Text(isMulti ? '全部下载' : '继续下载'),
                                    ),
                                  TextButton.icon(
                                    style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                      ),
                                      minimumSize: const Size(0, 32),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    onPressed: () => _toggleVideoFollowing(
                                      title: group.videoTitle,
                                      videoId: group.videoId,
                                      coverUrl: group.coverUrl,
                                      preferredSourceName: group.sourceName,
                                      fallbackVideo: VideoItem(
                                        normalizedKey: group.groupKey,
                                        title: group.videoTitle,
                                        coverUrl: group.coverUrl,
                                        primarySourceName: group.sourceName,
                                        updatedAt: DateTime.now()
                                            .millisecondsSinceEpoch,
                                      ),
                                    ),
                                    icon: Icon(
                                      hasAutoSub
                                          ? Icons.notifications_active_rounded
                                          : Icons.autorenew_rounded,
                                      size: 16,
                                      color: hasAutoSub ? cs.primary : null,
                                    ),
                                    label:
                                        Text(hasAutoSub ? '已追片' : '追片下载'),
                                  ),
                                  TextButton(
                                    style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                      ),
                                      minimumSize: const Size(0, 32),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    onPressed: dm.isSyncingExtras(group.groupKey)
                                        ? null
                                        : () => _syncExtrasForGroup(dm, group),
                                    child: Text(
                                      dm.isSyncingExtras(group.groupKey)
                                          ? '补全中'
                                          : '补弹评',
                                    ),
                                  ),
                                  if (isMulti)
                                    TextButton(
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                        ),
                                        minimumSize: const Size(0, 32),
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      onPressed: () {
                                        setState(() {
                                          if (expanded) {
                                            _expandedDownloadGroups
                                                .remove(group.groupKey);
                                          } else {
                                            _expandedDownloadGroups
                                                .add(group.groupKey);
                                          }
                                        });
                                      },
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(expanded ? '收起' : '选集'),
                                          const SizedBox(width: 2),
                                          AnimatedRotation(
                                            turns: expanded ? 0.5 : 0.0,
                                            duration: const Duration(
                                              milliseconds: 190,
                                            ),
                                            curve: Curves.easeOutCubic,
                                            child: const Icon(
                                              Icons.expand_more_rounded,
                                              size: 17,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 4),
                            IconButton(
                              tooltip: isMulti ? '删除全部' : '删除',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 32,
                                minHeight: 32,
                              ),
                              onPressed: () => _confirmDeleteGroup(dm, group),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 18,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (isMulti)
            SmoothCollapse(
              expanded: expanded,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Divider(height: 1),
                  ListView.separated(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    itemCount: group.tasks.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, epIdx) {
                      final t = group.tasks[epIdx];
                      final isDone = t.status == DownloadStatus.completed;
                      final isActive = t.status == DownloadStatus.downloading ||
                          t.status == DownloadStatus.queued;
                      return InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: isDone ? () => _playOfflineGroup(group, t) : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 72,
                                child: Text(
                                  t.episodeTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tt.bodySmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  _downloadStatusText(t),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tt.labelSmall?.copyWith(
                                    color: isActive
                                        ? cs.primary
                                        : cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              if (isDone) ...[
                                IconButton(
                                  tooltip: '播放',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => _playOfflineGroup(group, t),
                                  icon: const Icon(
                                    Icons.play_arrow_rounded,
                                    size: 19,
                                  ),
                                ),
                                IconButton(
                                  tooltip: '投屏',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => CastSheet.show(
                                    context,
                                    title: '${t.videoTitle} ${t.episodeTitle}',
                                    mediaUrl: t.localPath,
                                    isLocalFile: true,
                                  ),
                                  icon: const Icon(
                                    Icons.cast_rounded,
                                    size: 17,
                                  ),
                                ),
                              ] else if (isActive)
                                IconButton(
                                  tooltip: '暂停',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => dm.pause(t.taskKey),
                                  icon: const Icon(
                                    Icons.pause_rounded,
                                    size: 18,
                                  ),
                                )
                              else
                                IconButton(
                                  tooltip: '继续下载',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => dm.startNow(t.taskKey),
                                  icon: const Icon(
                                    Icons.download_rounded,
                                    size: 18,
                                  ),
                                ),
                              IconButton(
                                tooltip: '删除',
                                visualDensity: VisualDensity.compact,
                                onPressed: () async {
                                  final ok = await _confirmDestructive(
                                    title: '删除离线文件',
                                    content:
                                        '将删除「${t.videoTitle} ${t.episodeTitle}」的离线文件。',
                                  );
                                  if (!ok) return;
                                  await dm.delete(t.taskKey);
                                },
                                icon: const Icon(
                                  Icons.close_rounded,
                                  size: 16,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _SectionSegmentItem extends StatelessWidget {
  const _SectionSegmentItem({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fg = selected ? cs.onPrimary : cs.onSurfaceVariant;
    final countText = count > 99 ? '99+' : '$count';

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 190),
                    curve: Curves.easeOutCubic,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: fg,
                    ),
                    child: Text(label),
                  ),
                  if (count > 0) ...[
                    const SizedBox(width: 2.5),
                    AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 190),
                      curve: Curves.easeOutCubic,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: selected
                            ? cs.onPrimary.withValues(alpha: 0.86)
                            : cs.onSurfaceVariant.withValues(alpha: 0.78),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                      child: Text(countText),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
